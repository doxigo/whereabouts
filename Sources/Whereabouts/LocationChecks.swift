import Foundation

extension Monitor {
    // MARK: Geo

    /// One location check: evaluate, record history, alert, maybe engage the kill switch.
    @discardableResult
    func checkGeo() async -> GeoStatus {
        let pathAtStart = pathChanges
        if settings.strictProtection && geo.kind != .safe { await reconcileProtection() }
        if let verificationTask, !verificationTask.isCancelled { await verificationTask.value }
        guard pathAtStart == pathChanges, !Task.isCancelled else { return geo }
        // Until the VPN is up, a check would only find the bare connection and block the VPN again.
        if vpn.starting && kill.held { return geo }
        if geoInFlight {
            return await withCheckedContinuation { geoWaiters.append($0) }
        }
        geoInFlight = true
        defer {
            if pathAtStart == pathChanges {
                geoInFlight = false
                if geoRecheckQueued {
                    let waiters = geoWaiters
                    geoWaiters = []
                    Task {
                        let result = pathAtStart == pathChanges ? await checkGeo() : geo
                        waiters.forEach { $0.resume(returning: result) }
                    }
                }
            }
        }

        var status: GeoStatus
        let lookupStarted = DispatchTime.now()
        guard !settingsNeedRecovery else {
            geo = GeoStatus(kind: .unknown, message: "Recover your settings before resuming monitoring.")
            sensitiveApps.approval(nil, interval: settings.intervalMs)
            return geo
        }
        let automatic = settings.automaticProfiles && settings.connectionProfilesEnabled
        let needsVPN = automatic && settings.connectionProfiles.contains { $0.vpnService != nil }
        let services = needsVPN && !testing ? await vpnServices() : nil
        let service = testing ? geo.vpnName : services.flatMap(uniqueVPNService)
        guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
        let sample: (Location, Provider)?
        if let lookup { sample = await lookup() }
        else { sample = await lookupExit(settings: settings, vpn: service) }
        guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
        if sample == nil {
            sensitiveApps.approval(nil, interval: settings.intervalMs)
            if !testing { AlibiHost.publish(nil) }
        }
        if let (location, source) = sample {
            if automatic {
                automaticProfileID = matchingProfile(settings.connectionProfiles, ip: location.ip, vpn: service)?.id
            }
            let rules = effectiveSettings
            let verdict = evaluateLocation(location, rules)
            if !permitsSensitiveApps(verdict.kind, location: location, settings: rules) {
                sensitiveApps.approval(nil, interval: settings.intervalMs)
            }
            if verdict.kind != .safe {
                await holdForInconclusiveCheck()
                guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
            }
            // Naming the VPN takes a process, and the answer only changes with the way out. Without a name yet, look again.
            // That goes on during the second lookup, so a stop hardly ever waits for it.
            let way = testing ? nil : outgoingInterface(), known = vpnLookup
            let look = !testing && (needsVPN || known == nil || known?.interface != way || known?.name == way)
            async let named = look ? activeVpnName(in: services) : testing && needsVPN ? service ?? known?.name : known?.name
            // A single bad provider response must not be able to cut the network.
            var confirmed: Bool?
            if verdict.kind == .violation, let reason = verdict.reason, settings.confirmViolations {
                confirmed = await confirm(location, source, reason, rules)
            }
            let vpnName = await named
            guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
            vpnLookup = (way, vpnName)
            let identity = [location.ip, location.cityPlace, location.asn.map { "AS\($0)" }, location.isp].compactMap { $0 }.joined(separator: " | ")
            let provider = source.rawValue
            recordProtection("Location check", "\(provider) metadata: \(identity). \(verdict.message)",
                             location: TimelineLocation(place: location.cityPlace, ip: location.ip, asn: location.asn,
                                                        isp: location.isp, source: provider, message: verdict.message))
            if let confirmed {
                if source == .custom { recordProtection("Confirmation", "Waiting for a repeated result from the custom provider.") }
                else { recordProtection("Confirmation", "Independent provider \(confirmed ? "confirmed" : "did not confirm") this violation for \(location.ip ?? "unknown IP").") }
            }
            status = GeoStatus(kind: verdict.kind, location: location.metadataIssue == nil ? location : nil, checkedAt: Date(),
                               message: confirmed == false ? verdict.message + (source == .custom ? " Waiting for another matching check." : " The second provider did not confirm this result.") : verdict.message,
                               confirmed: confirmed, vpnName: vpnName, vpnService: needsVPN ? service : vpnName)
        } else if kill.active {
            guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
            // Our own block stops every lookup, so this failure says nothing new: keep
            // the last answer (and its check time) instead of calling the block "offline".
            recordProtection("Location check", "Location services did not answer while the firewall was active.")
            if kill.verifying { verificationGeneration = nil }
            if geo.location == nil {
                geo = GeoStatus(kind: .unknown, message: kill.held ? "Can't check your location yet. The network stays blocked until a check finds it allowed."
                                : "Can't check your location while the network is blocked.")
            }
            return geo
        } else if !(settings.killSwitch && settings.strictProtection) && pathSatisfied && unknownStreak == 0 && geo.location != nil {
            // One unanswered check on an unchanged route is nearly always a few seconds of resets
            // upstream. Keep the last answer and its check time until the next check. A route
            // change, wake or sleep clears geo.location first, so this never hides one.
            unknownStreak = 1
            recordProtection("Location check", "Location services did not answer. Keeping the last result until the next check.")
            return geo
        } else {
            // "No route out" vs "the provider is broken": addresses survive sleep and
            // VPN transitions, so only a real probe can tell them apart.
            var offline = !pathSatisfied
            if !offline && !(settings.killSwitch && settings.strictProtection) { offline = !(await reachability()) }
            status = GeoStatus(kind: offline ? .offline : .unknown, checkedAt: Date(),
                               message: offline ? "No internet connection." : "Unable to check your location (provider unavailable).")
        }
        guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
        if status.location == nil { automaticProfileID = nil; recordProtection("Location check", status.message) }
        if status.confirmed == false && !testing { invalidateExitMetadata() }
        protection.accept(&status)
        if status.confirmed == true, let location = status.location { status.message = evaluateLocation(location, effectiveSettings).message }
        let baselineChanged = geo.location != status.location
        if baselineChanged { leakCheckedAt = nil; leak = LeakStatus() }
        geo = status
        geoBefore = nil
        let permitted = permitsSensitiveApps(status.kind, location: status.location, settings: effectiveSettings)
        sensitiveApps.approval(permitted ? lookupStarted : nil, interval: settings.intervalMs)
        if !testing, !settings.privacyMode, sample != nil { AlibiHost.publish(status.verifiedLocation) }
        publishStatus(status)

        let code = status.location?.countryCode
        let isp = status.location?.isp
        let becameViolation = status.kind == .violation && prevKind != .violation
        let recovered = status.kind == .safe && prevKind == .violation
        // Same country, new provider: invisible to the country rule, and exactly what a silent VPN drop looks like.
        // A new name on the same AS number is the other lookup service naming it its own way.
        let asn = status.location?.asn
        let ispChangedTo = settings.alertOnIspChange && isp != nil && prevIsp != nil && isp != prevIsp && (asn == nil || asn != prevAsn) ? isp : nil

        // One failed lookup is nearly always a blip; log it only once it persists.
        unknownStreak = status.kind == .unknown ? unknownStreak + 1 : 0
        let changed = status.kind != prevKind || code != prevCode
        let loggable = switch status.kind {
        case .safe, .violation: changed
        case .unknown: unknownStreak == 2
        case .offline, .checking: false
        }
        if loggable && settings.recordsHistory {
            let entry = HistoryEntry(ts: Date().timeIntervalSince1970 * 1000, ip: status.location?.ip, countryCode: code,
                                     country: status.location?.country, city: status.location?.city, isp: isp,
                                     isVpn: status.location?.isVpn, status: HistoryStatus(rawValue: status.kind.rawValue) ?? .unknown)
            history.insert(entry, at: 0)
            if history.count > Store.maxHistory { history.removeLast(history.count - Store.maxHistory) }
            if !testing, let error = Store.save(history) { storageError = error }
        }

        // Only a real "safe" is clear — offline is exactly what an engaged block looks like.
        reportTriggerState("geo", status.kind == .violation ? .violating : status.kind == .safe ? .clear : .unknown)
        prevKind = status.kind
        prevCode = code
        if let isp { prevIsp = isp; prevAsn = asn }
        if becameViolation { countFrontTabAsTold(status.location) }
        if becameViolation || recovered { toldUnsure = false }
        let stopped = kill.active
        await reconcileProtection { [self] in
            if becameViolation {
                guard prevKind == .violation, !toldUnsure else { return }
                let words = slipWords(status)
                notify(words.title, words.body, sound: true, topic: "geo")
            } else if recovered {
                // Checking again already: the next check that finds you back says so.
                guard geo.kind == .safe else { prevKind = .violation; return }
                let words = backWords(wasStopped: stopped)
                notify(words.title, words.body, topic: "geo")
            } else if let ispChangedTo {
                let cause = status.kind == .safe && status.vpnName == nil ? vpn.name.map { "\($0) turned off. " } : nil
                notify("Your provider changed", (cause ?? "") + "You’re now connected through \(ispChangedTo)."
                       + (cause == nil ? " That’s normal if you switched Wi-Fi or VPN." : ""))
            }
        }
        guard pathChanges == pathAtStart else { return geo }
        await rememberVPN(status)
        guard pathChanges == pathAtStart else { return geo }
        if !testing, baselineChanged, !sensitiveApps.preflighting, !isCheckingAll, leakSchedule != nil, !kill.active { startLeakSchedule() }
        if !testing {
            rereadAlibiWish()
            if settings.matchingSystemSettings { Task { await syncTimeZone() } }
        }
        return status
    }

    /// Stops or frees the internet as the last check asks. `tell` runs once, right after, so a message can say how that
    /// went. It never holds up the stop, and doesn't wait for one that hangs.
    func reconcileProtection(thenTell tell: @escaping () -> Void) async {
        var told = false
        func once() { if !told { told = true; tell() } }
        let late = Task {
            try? await Task.sleep(for: .milliseconds(testing ? 500 : 3000))
            if !Task.isCancelled { once() }
        }
        await reconcileProtection()
        late.cancel()
        once()
    }

    /// Whether this asks for a stop that isn't there, or can't be confirmed.
    func stopIsUnsure(_ geo: GeoStatus) -> Bool {
        if case .block = ProtectionState.action(settings: settings, geo: geo, site: site, kill: kill, paused: false) { return true }
        return kill.degraded
    }

    /// A stop lets nothing out, your VPN included, so it never ends by itself.
    static let stopped = "Your internet is stopped. Open Whereabouts to get back online."
    static let unsureStop = "Your internet may not be stopped. Turn off Wi-Fi to be safe."

    /// What's wrong with a place. Not `sure`: a second lookup hasn't agreed, or something changed since.
    func slipTitle(_ loc: Location?, sure: Bool) -> String {
        let there = loc?.countryCode.map(Countries.phrase) ?? loc?.place ?? "an unknown country"
        return switch loc.flatMap({ evaluateLocation($0, effectiveSettings).reason }) {
        case .isp: "Your provider \(sure ? "isn’t" : "may not be") one you expect"
        case .profile: "Your connection \(sure ? "doesn’t" : "may not") match “\(effectiveSettings.activeProfile?.name ?? "your profile")”"
        default: "You \(sure ? "appear" : "may appear") to be in \(there)"
        }
    }

    /// What a notification says about `slip`, going by what became of the internet since. `answer()` has the window's words.
    func slipWords(_ slip: GeoStatus) -> (title: String, body: String) {
        let rules = effectiveSettings, loc = slip.location
        let there = loc?.countryCode.map(Countries.phrase) ?? loc?.place ?? "an unknown country"
        // The network can change again before this is sent, and then nobody knows yet.
        let current = geo.location == loc, agreed = slip.confirmed != false, sure = current && agreed

        let title = slipTitle(loc, sure: sure)
        let cause: String? = switch loc.flatMap({ evaluateLocation($0, rules).reason }) {
        case .isp: "You’re connected through \(loc?.isp ?? "another one")."
        case .profile: "You appear to be in \(there)."
        default: nil
        }

        if stopIsUnsure(slip) { return (title, Self.unsureStop) }
        if kill.active, !kill.held {
            return (title, [cause, Self.stopped].compactMap { $0 }.joined(separator: " "))
        }
        guard current else { return (title, "Open Whereabouts to see where you appear now.") }
        guard agreed else {
            return (title, "One lookup says so, but a second one hasn’t agreed yet."
                    + (kill.active ? " \(answer().detail)" : settings.killSwitch && !kill.suppressed ? " If it does, your internet is stopped." : ""))
        }
        if slip.vpnName == nil, let name = vpn.name { return (title, "\(name) turned off. You’re still online.") }
        return (title, cause.map { "\($0) You’re still online." } ?? answer().detail)
    }

    /// The end of a slip. `wasStopped`: until this check.
    func backWords(wasStopped: Bool) -> (title: String, body: String) {
        let there = geo.location?.countryCode.map(Countries.phrase) ?? "a place you allow"
        return ("You’re back where you should be",
                kill.active ? "Your internet may still be stopped. If it is, press Go Online Anyway in Whereabouts."
                    : "You appear to be in \(there)\(wasStopped ? ", and your internet works again" : "").")
    }
}
