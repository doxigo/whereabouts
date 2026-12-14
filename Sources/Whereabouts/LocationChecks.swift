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
        let service: String?
        if needsVPN && !testing { service = await connectedVPNService() }
        else { service = testing ? geo.vpnName : nil }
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
            // Naming the VPN takes a process or two, and the answer only changes with the interfaces.
            let interfaces = testing ? [] : ipv4InterfaceNames()
            if needsVPN && service != nil {
                vpnLookup = (interfaces, service)
            } else if !testing && (needsVPN || vpnLookup?.interfaces != interfaces) {
                let name = await activeVpnName(checkServices: !needsVPN)
                guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
                vpnLookup = (interfaces, name)
            }
            let vpnName = vpnLookup?.name
            // A single bad provider response must not be able to cut the network.
            var confirmed: Bool?
            if verdict.kind == .violation, let reason = verdict.reason, settings.confirmViolations {
                confirmed = await confirm(location, source, reason, rules)
            }
            guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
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
                               confirmed: confirmed, vpnName: vpnName)
        } else if kill.active {
            guard pathChanges == pathAtStart, !Task.isCancelled else { return geo }
            // Our own block stops every lookup, so this failure says nothing new: keep
            // the last answer (and its check time) instead of calling the block "offline".
            recordProtection("Location check", "Location services did not answer while the firewall was active.")
            if kill.verifying { verificationGeneration = nil }
            if geo.location == nil {
                geo = GeoStatus(kind: .unknown, message: kill.held ? "Can't check your location yet after sleep. The network stays blocked until a check finds it allowed."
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
        fireGeoAlerts(status, becameViolation: becameViolation, recovered: recovered, ispChangedTo: ispChangedTo)
        prevKind = status.kind
        prevCode = code
        if let isp { prevIsp = isp; prevAsn = asn }
        await reconcileProtection()
        guard pathChanges == pathAtStart else { return geo }
        if !testing, baselineChanged, !sensitiveApps.preflighting, !isCheckingAll, leakSchedule != nil, !kill.active { startLeakSchedule() }
        if !testing {
            rereadAlibiWish()
            if settings.matchingSystemSettings { Task { await syncTimeZone() } }
        }
        return status
    }

    private func fireGeoAlerts(_ status: GeoStatus, becameViolation: Bool, recovered: Bool, ispChangedTo: String?) {
        if becameViolation {
            notify("Location not allowed", status.message, sound: true, topic: "geo")
        } else if recovered {
            notify("Location allowed again", status.message, topic: "geo")
        } else if let isp = ispChangedTo {
            notify("Provider changed", "You're now connected through \(isp).")
        }
    }
}
