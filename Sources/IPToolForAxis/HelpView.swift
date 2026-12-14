// SPDX-FileCopyrightText: 2026 Michael Resch
// SPDX-License-Identifier: EUPL-1.2

import AxisCore
import SwiftUI

// Help window (Help menu): topics in a sidebar with search, every function in a sentence or
// two. A SwiftUI window instead of an Apple Help Book: standard controls (split view, sidebar,
// search field), the texts go through tr() like the rest of the UI, no Help Viewer, no help
// index to build. Keep it in step with the menus, the toolbar and the columns.

struct HelpTopic: Identifiable, Hashable {
    enum Group: CaseIterable { case introduction, topics, more }

    let id: String
    let group: Group
    let title: String
    let icon: String
    var intro: String? = nil
    var items: [HelpItem] = []

    /// Does the topic contain the search text (title, terms or texts)?
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return ([title, intro ?? ""] + items.flatMap { [$0.term, $0.text] })
            .contains { $0.localizedStandardContains(q) }
    }
}

struct HelpItem: Hashable {
    let term: String
    let text: String
}

extension HelpTopic.Group {
    var title: String {
        switch self {
        case .introduction: tr("Introduction")
        case .topics: tr("Topics")
        case .more: tr("More")
        }
    }
}

/// Help › IP Tool for AXIS Help
struct HelpMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button(tr("IP Tool for AXIS Help")) { openWindow(id: "help") }
            .keyboardShortcut("?", modifiers: .command)
    }
}

struct HelpView: View {
    private let topics = helpTopics
    @State private var selection: String? = "welcome"
    @State private var search = ""

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(HelpTopic.Group.allCases, id: \.self) { group in
                    let shown = topics.filter { $0.group == group && $0.matches(search) }
                    if !shown.isEmpty {
                        Section(group.title) {
                            ForEach(shown) { topic in
                                Label(topic.title, systemImage: topic.icon).tag(topic.id)
                            }
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .sidebar, prompt: tr("Search Help"))
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            if let topic = topics.first(where: { $0.id == selection }) {
                HelpTopicView(topic: topic, highlight: search)
            } else {
                ContentUnavailableView(tr("Choose a topic"), systemImage: "questionmark.circle")
            }
        }
        .navigationTitle(tr("IP Tool for AXIS Help"))
        .onChange(of: search) {
            // Keep a visible topic selected while searching
            let shown = topics.filter { $0.matches(search) }
            if !shown.contains(where: { $0.id == selection }) { selection = shown.first?.id }
        }
    }
}

struct HelpTopicView: View {
    let topic: HelpTopic
    let highlight: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Label {
                    Text(topic.title)
                } icon: {
                    Image(systemName: topic.icon).foregroundStyle(.tint)
                }
                .font(.largeTitle.weight(.bold))
                .padding(.bottom, 4)
                if let intro = topic.intro {
                    Text(intro).font(.title3)
                }
                ForEach(topic.items, id: \.self) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.term).font(.headline)
                        Text(item.text)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .padding(28)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .id(topic.id) // scroll back to the top for every topic
    }
}

/// A menu entry without the trailing “…” for the shortcut list.
private func menuTitle(_ key: String) -> String {
    tr(key).trimmingCharacters(in: CharacterSet(charactersIn: "… "))
}

var helpTopics: [HelpTopic] {
    [
        HelpTopic(id: "welcome", group: .introduction, title: tr("Welcome"), icon: "web.camera",
                  intro: tr("IP Tool for AXIS finds Axis network cameras on the local network and does their basic configuration. Cameras are found via Bonjour (mDNS) and SSDP, and the list keeps itself up to date: every device is pinged every 2 seconds and queried every 10 seconds.")),
        HelpTopic(id: "start", group: .introduction, title: tr("First Steps"), icon: "graduationcap", items: [
            HelpItem(term: tr("1. Find cameras"),
                     text: tr("Start the app: cameras on the local network appear by themselves within a few seconds. Cameras in another subnet or behind a router can be added with File › Manual Cameras.")),
            HelpItem(term: tr("2. Set the password"),
                     text: tr("A camera in factory state shows “No password set”. Click the status to create the administrator and set power line frequency, mounting position and IPv6.")),
            HelpItem(term: tr("3. Log in"),
                     text: tr("For a configured camera, click “Not logged in” and enter its credentials. Actions that need a login also ask for it by themselves.")),
            HelpItem(term: tr("4. Configure"),
                     text: tr("Select a camera and use the toolbar or the Device menu: network, date & time, firmware. Several cameras at once: Configure Multiple.")),
        ]),

        HelpTopic(id: "list", group: .topics, title: tr("Device list"), icon: "list.bullet.rectangle", items: [
            HelpItem(term: tr("Sorting, filtering, columns"),
                     text: tr("Click a column header to sort. The filter field in the toolbar narrows the list. Right-click a column header to show or hide columns, e.g. Interface. Select several devices with ⌘-click or ⇧-click.")),
            HelpItem(term: tr("Host name, IPv4 and IPv6 address"),
                     text: tr("Links: a click opens the web interface via exactly this address. Browsers cannot open a link-local IPv6 address (fe80::…) directly: the URL including the interface is copied instead, to paste into the browser. Device › Open Website via IPv6 forwards it locally instead.")),
            HelpItem(term: tr("Firmware"),
                     text: tr("An arrow symbol means axis.com offers newer firmware for this model.")),
            HelpItem(term: tr("Ping"),
                     text: tr("Response time of the ping every 2 seconds; a triangle means no reply. The symbol at the right edge shows the route: a branch means the camera is reached via a router (another subnet), an orange triangle means it is in a subnet this Mac has no address in.")),
            HelpItem(term: tr("Connection"),
                     text: tr("Lock: green = HTTPS with a certificate that is valid for the host name, grey = HTTPS with a certificate that is not (e.g. self-signed; still encrypted), red = unencrypted HTTP.")),
            HelpItem(term: tr("Double-click and context menu"),
                     text: tr("A double-click on a row opens the network settings. The context menu (right-click) contains all device actions and copies addresses, the serial number or all details.")),
        ]),
        HelpTopic(id: "status", group: .topics, title: tr("Status"), icon: "checkmark.circle", items: [
            HelpItem(term: tr("Status"),
                     text: tr("Logged in, Not logged in, No password set (factory state), Wrong password, Offline, Different subnet, Hostname not resolved, No VAPIX response or No HTTPS. A status in link color can be clicked: it opens the login, the initial password or the command for a different subnet. “M” marks manually added cameras.")),
            HelpItem(term: tr("Different subnet"),
                     text: tr("The camera is on this network but has an address in another subnet, e.g. 192.168.0.90 in factory state. Click the status: the app shows a command that gives this Mac a temporary second address in that subnet.")),
            HelpItem(term: tr("Wrong password"),
                     text: tr("The user name or password was rejected, or the user is not an administrator. Click the status to log in again.")),
        ]),
        HelpTopic(id: "actions", group: .topics, title: tr("Device actions"), icon: "slider.horizontal.3", items: [
            HelpItem(term: tr("Open Website (⌘O)"),
                     text: tr("Opens the camera's web interface in the default browser.")),
            HelpItem(term: tr("Identify (⌘I)"),
                     text: tr("Makes the camera's LED flash, to find it on site.")),
            HelpItem(term: tr("Log In (⌘L)"),
                     text: tr("Enters user name and password. Credentials are kept in memory only while the app runs. Actions that need a login ask for it by themselves.")),
            HelpItem(term: tr("Set Password / Change Password"),
                     text: tr("In factory state: creates the first administrator and sets power line frequency, mounting position and IPv6. Otherwise: changes the password of an existing user.")),
            HelpItem(term: tr("Network (⇧⌘N)"),
                     text: tr("IPv4 via DHCP or static, subnet mask, gateway, DNS servers, host name and IPv6.")),
            HelpItem(term: tr("Date & Time (⇧⌘T)"),
                     text: tr("Time zone and NTP servers (or via DHCP); without NTP the clock can be set from this Mac.")),
            HelpItem(term: tr("Restart / Reset to Factory Defaults"),
                     text: tr("Both ask first. A reset can keep the network settings; otherwise the camera uses DHCP, or 192.168.0.90 without a DHCP server.")),
        ]),
        HelpTopic(id: "live", group: .topics, title: tr("Live View"), icon: "video", items: [
            HelpItem(term: tr("Live View (⇧⌘L)"),
                     text: tr("Shows the live image, which can be copied or saved. PTZ and zoom cameras: click to center the image there, double-click to zoom in, ⌥-click to zoom out, arrow keys move the camera. Focus, presets and lens calibration are in the camera controls.")),
        ]),
        HelpTopic(id: "firmware", group: .topics, title: tr("Firmware"), icon: "memorychip", items: [
            HelpItem(term: tr("Firmware"),
                     text: tr("Compares the firmware of the selected devices with axis.com and updates them, with a download from axis.com (requires signing in to My Axis) or a local file. Optionally resets the settings afterwards.")),
        ]),
        HelpTopic(id: "batch", group: .topics, title: tr("Configure Multiple"), icon: "square.stack.3d.up", items: [
            HelpItem(term: tr("Configure Multiple"),
                     text: tr("For two or more selected devices: initial password, power line frequency and mounting position, network (DHCP or sequential static addresses, also from a CSV file), host names from a pattern, time zone and NTP. The plan is shown for checking before anything changes.")),
        ]),
        HelpTopic(id: "file", group: .topics, title: tr("File menu"), icon: "plus.rectangle.on.rectangle", items: [
            HelpItem(term: tr("Search Again (⌘R)"),
                     text: tr("Clears the list and searches again.")),
            HelpItem(term: tr("Manual Cameras (⌘N)"),
                     text: tr("Adds cameras the search does not find, e.g. in another subnet: IP addresses, host names, http(s) URLs, ranges (192.168.0.10-20), CIDR prefixes (192.168.0.0/24) or wildcards (192.168.0.*). They are monitored like found cameras and kept for the next start.")),
            HelpItem(term: tr("Export Device List (⇧⌘E)"),
                     text: tr("Saves the list as CSV or JSON.")),
            HelpItem(term: tr("Forget Stored Credentials"),
                     text: tr("Removes all logins entered since the app started.")),
        ]),

        HelpTopic(id: "settings", group: .more, title: tr("Settings"), icon: "gearshape", items: [
            HelpItem(term: tr("Use HTTPS only"),
                     text: tr("Never falls back to unencrypted HTTP; devices without HTTPS show “No HTTPS”.")),
            HelpItem(term: tr("Update checks"),
                     text: tr("Check axis.com for newer firmware and GitHub for a new version of the app. Only the model or the app version is sent; nothing is installed automatically.")),
        ]),
        HelpTopic(id: "keys", group: .more, title: tr("Keyboard Shortcuts"), icon: "keyboard", items: [
            ("⌘R", "Search Again"), ("⌘N", "Manual Cameras…"), ("⇧⌘E", "Export Device List…"),
            ("⌘O", "Open Website"), ("⇧⌘L", "Live View…"), ("⌘I", "Identify"), ("⌘L", "Log In…"),
            ("⇧⌘N", "Network…"), ("⇧⌘T", "Date & Time…"), ("⌘?", "IP Tool for AXIS Help"),
        ].map { HelpItem(term: $0.0, text: menuTitle($0.1)) }),
        HelpTopic(id: "cli", group: .more, title: tr("Command line"), icon: "terminal", items: [
            HelpItem(term: "ip-tool-for-axis-cli",
                     text: tr("The same functions in Terminal: list, info, init, net, time, identify, restart, reset, batch, firmware, ptz. “ip-tool-for-axis-cli help” lists all options.")),
        ]),
        HelpTopic(id: "trouble", group: .more, title: tr("Troubleshooting"), icon: "wrench.and.screwdriver", items: [
            HelpItem(term: tr("No cameras found"),
                     text: tr("macOS must allow the app to access the local network: System Settings › Privacy & Security › Local Network. Cameras behind a router are not found by the search – add them manually.")),
            HelpItem(term: tr("Different subnet"),
                     text: tr("The camera is on this network but has an address in another subnet, e.g. 192.168.0.90 in factory state. Click the status: the app shows a command that gives this Mac a temporary second address in that subnet.")),
        ]),
    ]
}
