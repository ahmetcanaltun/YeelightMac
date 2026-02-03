import ProjectDescription

let project = Project(
    name: "YeelightMac",
    targets: [
        .target(
            name: "YeelightMac",
            destinations: .macOS,
            product: .app,
            bundleId: "com.ahmetaltun.yeelightmac",
            deploymentTargets: .macOS("14.0"),
            infoPlist: .extendingDefault(with: [
                "LSUIElement": true,
                "NSAppTransportSecurity": ["NSAllowsArbitraryLoads": true]
            ]),
            sources: ["Sources/YeelightMac/**"],
            resources: ["Sources/YeelightMac/Resources/**"],
            dependencies: [
                .target(name: "YeelightWidgetExtension")
            ],
            settings: .settings(base: [
                "CODE_SIGN_IDENTITY": "-",
                "CODE_SIGNING_REQUIRED": "NO"
            ])
        ),
        .target(
            name: "YeelightWidgetExtension",
            destinations: .macOS,
            product: .appExtension,
            bundleId: "com.ahmetaltun.yeelightmac.widget",
            deploymentTargets: .macOS("14.0"),
            infoPlist: .extendingDefault(with: [
                "NSExtension": [
                    "NSExtensionPointIdentifier": "com.apple.widgetkit-extension"
                ]
            ]),
            sources: ["Sources/YeelightWidget/**"],
            settings: .settings(base: [
                "CODE_SIGN_IDENTITY": "-",
                "CODE_SIGNING_REQUIRED": "NO"
            ])
        ),
        .target(
            name: "YeelightMacTests",
            destinations: .macOS,
            product: .unitTests,
            bundleId: "com.ahmetaltun.yeelightmac.tests",
            deploymentTargets: .macOS("14.0"),
            sources: ["Tests/YeelightMacTests/**"],
            dependencies: [
                .target(name: "YeelightMac")
            ],
            settings: .settings(base: [
                "CODE_SIGN_IDENTITY": "-",
                "CODE_SIGNING_REQUIRED": "NO"
            ])
        )
    ]
)
