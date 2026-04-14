//
//  Untitled.swift
//  CodeReviewerPlugin
//
//  Created by Smriti on 12/04/26.
//

import PackagePlugin

@main
struct CodeReviewerBuildToolPlugin: BuildToolPlugin {

    func createBuildCommands(context: PluginContext, target: Target) throws -> [Command] {
        guard let target = target as? SourceModuleTarget else { return [] }

        let tool = try context.tool(named: "CodeReviewerPluginCLI")
        let outputDirectory = context.pluginWorkDirectory.appending("CodeReviewerOutputs")

        return target.sourceFiles.compactMap { file in
            guard file.path.extension == "swift" else { return nil }

            let outputFile = outputDirectory.appending("\(file.path.stem).review")

            return .buildCommand(
                displayName: "Running code review on \(file.path.lastComponent)",
                executable: tool.path,
                arguments: [file.path.string, outputFile.string],
                outputFiles: [outputFile]
            )
        }
    }
}
