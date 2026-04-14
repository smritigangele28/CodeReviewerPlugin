# CodeReviewerPlugin

`CodeReviewerPlugin` is a Swift Package build tool plugin that reviews Swift source files during `swift build`.

It currently checks for:

- Strong `self` captures in async or escaping closures
- Captured mutable state in async closures
- Missing `await` on actor-isolated member access
- Optional LLM-based suggestions through the OpenAI Responses API

## Use In Another Project

You can use this package in another Swift Package project in two ways:

1. Attach the build tool plugin to one of your targets
2. Run the analyzer executable directly on individual Swift files

## Option 1: Add The Plugin To Another Swift Package

### 1. Add this package as a dependency

If your other project uses SwiftPM, add this package to its `Package.swift`.

For a local checkout:

```swift
dependencies: [
    .package(path: "/absolute/path/to/CodeReviewerPlugin")
]
```

For a Git repository:

```swift
dependencies: [
    .package(url: "https://github.com/your-name/CodeReviewerPlugin.git", branch: "main")
]
```

### 2. Attach the plugin to your target

Add the plugin to the target you want reviewed:

```swift
targets: [
    .target(
        name: "MyApp",
        plugins: [
            .plugin(name: "CodeReviewerPlugin", package: "CodeReviewerPlugin")
        ]
    )
]
```

### 3. Build your project

Run:

```bash
swift build
```

During the build, the plugin will scan each Swift file in that target and emit warnings in compiler-style output.

Example:

```text
Sources/MyApp/ViewModel.swift:42: warning: [weak-self] Closure captures self strongly across an asynchronous or escaping boundary; consider [weak self] or explicitly documenting the ownership.
```

## Use In Xcode

If your other project is opened in Xcode, you can add this package through the Xcode package dependency flow.

### 1. Add the package dependency

In Xcode:

1. Open your project
2. Go to `File > Add Package Dependencies...`
3. Enter the package location

Use one of these:

- A Git URL like `https://github.com/your-name/CodeReviewerPlugin.git`
- A local path if you are testing from a local checkout

### 2. Add the plugin to your target

After Xcode resolves the package:

1. Select your project in the navigator
2. Select the app or framework target you want to review
3. Open the `Build Phases` tab
4. Find the plugin or package plugin section
5. Add `CodeReviewerPlugin`

If your project uses Swift packages for target configuration, Xcode will surface the plugin attachment from the package manifest as well.

### 3. Build the target

Build your app normally with:

- `Product > Build`

Or use `Cmd+B`.

During the build, Xcode will show the plugin warnings in the issue navigator and build log.

### 4. Confirm the warnings appear

Once the plugin is attached, any matching code patterns in your Swift files should appear as warnings during build.

Examples:

- Strong `self` captured in a `Task` closure
- Mutable local state captured in an async callback
- Missing `await` for actor-isolated access

## Xcode Tips

- If you do not see warnings, try `Product > Clean Build Folder` and rebuild.
- Make sure the plugin is attached to the specific target that owns the Swift files you want reviewed.
- If you are testing from a local package path, re-resolve packages after pulling changes.
- Actor-isolation issues may appear as both plugin findings and Swift compiler errors.

## Option 2: Run The Analyzer Directly

You can also run the analyzer executable directly without attaching the plugin.

From this package directory:

```bash
swift build
.build/debug/CodeReviewerPluginCLI /absolute/path/to/File.swift
```

This is useful when you want to test the analyzer on a single file before integrating the plugin into another project.

## How To Check That It Works

Use the demo target in this package:

```bash
swift build
.build/debug/CodeReviewerPluginCLI Sources/DemoApp/main.swift
```

The demo file includes examples for:

- Weak `self` detection
- Async captured-state/data-flow checks
- Actor-isolation review scenarios
- LLM-friendly review examples

## Optional LLM Suggestions

LLM suggestions are disabled by default.

To enable them:

```bash
export CODEREVIEWER_ENABLE_LLM=1
export OPENAI_API_KEY=your_api_key
export OPENAI_MODEL=gpt-5.2
```

Then build or run the CLI again:

```bash
swift build
.build/debug/CodeReviewerPluginCLI /absolute/path/to/File.swift
```

If enabled, the analyzer will add extra `note` findings labeled `llm-suggestion`.

## Example Integration

Example `Package.swift` for another project:

```swift
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MyApp",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "/absolute/path/to/CodeReviewerPlugin")
    ],
    targets: [
        .executableTarget(
            name: "MyApp",
            plugins: [
                .plugin(name: "CodeReviewerPlugin", package: "CodeReviewerPlugin")
            ]
        )
    ]
)
```

## Notes

- This plugin works best in SwiftPM-based projects.
- It can also be used from Xcode projects that support Swift package plugins.
- Some actor-isolation issues are also compile-time Swift errors. In those cases, the plugin and the compiler may both flag the same code.
- If you use the plugin in Xcode with a Swift package target, Xcode will surface the warnings during build just like SwiftPM does.
