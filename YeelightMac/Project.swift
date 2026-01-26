import ProjectDescription

let project = Project(
    name: "YeelightMac",
    packages: [],
    targets: [
        Target(
            name: "YeelightMac",
            platform: .macOS,
            product: .app,
            bundleId: "com.ahmetaltun.yeelightmac",
            deploymentTarget: .macOS(targetVersion: "13.0"),
            infoPlist: .default,
            sources: ["Sources/YeelightMac/**"],
            settings: Settings.settings(base: ["CODE_SIGN_IDENTITY": "-", "CODE_SIGNING_REQUIRED": "NO"])
        )
    ]
)
