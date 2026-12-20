import ProjectDescription

// App Groups need a real team identifier, so the widget can only share state
// with the app when the bundle is signed with a development identity rather than
// the ad-hoc "-" signature. A free Apple ID ("Personal Team") is enough.
//
// Anyone else building this repo overrides the team with:
//     TUIST_DEVELOPMENT_TEAM=XXXXXXXXXX tuist generate
// and with no team at all it still builds ad-hoc — only the widget goes dark.
let developmentTeam = Environment.developmentTeam.getString(default: "LDLS3XMYC9")
let isSigned = !developmentTeam.isEmpty

let signing: SettingsDictionary = isSigned
    ? [
        "CODE_SIGN_IDENTITY": "Apple Development",
        "CODE_SIGN_STYLE": "Automatic",
        "DEVELOPMENT_TEAM": .string(developmentTeam)
      ]
    : [
        "CODE_SIGN_IDENTITY": "-",
        "CODE_SIGNING_REQUIRED": "NO"
      ]

/// Entitlements only make sense when there is a team to scope them to: an
/// App Group needs a team identifier, and applying the file without one makes
/// the ad-hoc build fail instead of quietly dropping the widget.
func entitlements(_ file: String) -> Entitlements? {
    isSigned ? .file(path: .relativeToRoot(file)) : nil
}

// The release command overrides these for the archive. Keep the app and
// its extension on the same marketing version and build number.
let versionInfo: [String: Plist.Value] = [
    "CFBundleShortVersionString": "$(MARKETING_VERSION)",
    "CFBundleVersion": "$(CURRENT_PROJECT_VERSION)"
]

let project = Project(
    name: "YeelightMac",
    // Local path while the package and the app move together; switched to the
    // remote URL and a version once the API settles.
    packages: [.package(path: "../YeelightKit")],
    settings: .settings(base: [
        "MARKETING_VERSION": "1.0",
        "CURRENT_PROJECT_VERSION": "1",
        "ENABLE_HARDENED_RUNTIME": "YES"
    ]),
    targets: [
        .target(
            name: "YeelightMac",
            destinations: .macOS,
            product: .app,
            bundleId: "com.ahmetaltun.yeelightmac",
            deploymentTargets: .macOS("26.0"),
            infoPlist: .extendingDefault(with: versionInfo.merging([
                // Not an LSUIElement any more: the app has a real desktop window,
                // so it belongs in the Dock and in Cmd-Tab. The menu bar item
                // stays alongside it.
                "NSAppTransportSecurity": ["NSAllowsArbitraryLoads": true],
                // Yeelight discovery is SSDP multicast to 239.255.255.250:1982 and
                // control is a direct TCP connection, so macOS asks the user for
                // local network access. Without a description the prompt is blank.
                "NSLocalNetworkUsageDescription":
                    "YeelightMac searches your local network for Yeelight devices and controls them directly, without going through the cloud.",
                "NSBonjourServices": ["_yeelight._tcp"]
            ]) { $1 }),
            sources: ["Sources/YeelightMac/**", "Sources/Shared/**"],
            resources: ["Sources/YeelightMac/Resources/**"],
            entitlements: entitlements("YeelightMac.entitlements"),
            dependencies: [
                .package(product: "YeelightKit"),
                .target(name: "YeelightWidgetExtension")
            ],
            // Amber, matching `Theme.amber`: the sidebar selection, switches and
            // segmented controls take the accent colour, and a `.tint` broad
            // enough to reach them would also fill every glass button.
            settings: .settings(base: signing.merging(
                ["ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "AccentColor",
                 "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon"]) { $1 })
        ),
        .target(
            name: "YeelightWidgetExtension",
            destinations: .macOS,
            product: .appExtension,
            bundleId: "com.ahmetaltun.yeelightmac.widget",
            deploymentTargets: .macOS("26.0"),
            infoPlist: .extendingDefault(with: versionInfo.merging([
                "NSExtension": [
                    "NSExtensionPointIdentifier": "com.apple.widgetkit-extension"
                ]
            ]) { $1 }),
            sources: ["Sources/YeelightWidget/**", "Sources/Shared/**"],
            resources: [
                "Sources/YeelightWidget/Resources/**",
                "Sources/YeelightMac/Resources/Assets.xcassets"
            ],
            entitlements: entitlements("YeelightWidget.entitlements"),
            settings: .settings(base: signing)
        ),
        .target(
            name: "YeelightMacTests",
            destinations: .macOS,
            product: .unitTests,
            bundleId: "com.ahmetaltun.yeelightmac.tests",
            deploymentTargets: .macOS("26.0"),
            sources: ["Tests/YeelightMacTests/**"],
            dependencies: [
                .target(name: "YeelightMac"),
                .package(product: "YeelightKit")
            ],
            settings: .settings(base: signing)
        )
    ]
)
