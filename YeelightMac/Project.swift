import ProjectDescription

let project = Project(
    name: "YeelightMac",
    targets: [
        .target(
            name: "YeelightMac",
            destinations: .macOS,
            product: .app,
            bundleId: "com.ahmetaltun.yeelightmac",
            deploymentTargets: .macOS("13.0"),
            infoPlist: .extendingDefault(with: [
                "LSUIElement": true,
                "NSAppTransportSecurity": ["NSAllowsArbitraryLoads": true]
            ]),
            sources: ["Sources/YeelightMac/**"],
            settings: .settings(base: [
                "CODE_SIGN_IDENTITY": "-",
                "CODE_SIGNING_REQUIRED": "NO"
            ])
        )
    ]
)
