//
//  main.swift
//  CodeReviewerPlugin
//
//  Created by Smriti on 12/04/26.
//

import Foundation
import SwiftParser
import SwiftSyntax

struct Violation: Hashable {
    let kind: String
    let message: String
    let line: Int
    let severity: String
}

struct Scope {
    var mutableNames: Set<String> = []
    var actorBindings: [String: String] = [:]
}

struct SymbolIndex {
    let actorTypes: Set<String>
}

final class SourceResolver {
    private let converter: SourceLocationConverter

    init(fileName: String, tree: SourceFileSyntax) {
        self.converter = SourceLocationConverter(fileName: fileName, tree: tree)
    }

    func line(of node: some SyntaxProtocol) -> Int {
        node.startLocation(converter: converter).line
    }
}

final class SymbolCollector: SyntaxVisitor {
    private(set) var actorTypes: Set<String> = []

    init() {
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        actorTypes.insert(node.name.text)
        return .visitChildren
    }
}

final class WeakSelfVisitor: SyntaxVisitor {
    private let resolver: SourceResolver
    private(set) var violations: [Violation] = []
    private var classDepth = 0

    init(resolver: SourceResolver) {
        self.resolver = resolver
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        classDepth += 1
        return .visitChildren
    }

    override func visitPost(_ node: ClassDeclSyntax) {
        classDepth -= 1
    }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        guard classDepth > 0 else { return .visitChildren }
        guard closureReferencesSelf(node) else { return .visitChildren }
        guard isPotentiallyEscaping(node) else { return .visitChildren }
        guard !hasWeakCapture(node) else { return .visitChildren }

        violations.append(
            Violation(
                kind: "weak-self",
                message: "Closure captures self strongly across an asynchronous or escaping boundary; consider [weak self] or explicitly documenting the ownership.",
                line: resolver.line(of: node),
                severity: "warning"
            )
        )

        return .visitChildren
    }

    private func closureReferencesSelf(_ node: ClosureExprSyntax) -> Bool {
        node.statements.description.contains("self.")
    }

    private func hasWeakCapture(_ node: ClosureExprSyntax) -> Bool {
        let signature = node.signature?.description ?? ""
        return signature.contains("weak self") || signature.contains("unowned self")
    }

    private func isPotentiallyEscaping(_ node: ClosureExprSyntax) -> Bool {
        guard let callName = nearestCallName(from: node) else { return false }

        let lowered = callName.lowercased()
        let keywords = [
            "task",
            "async",
            "detached",
            "completion",
            "handler",
            "dispatchqueue",
            "urlsession",
            "sink",
            "publisher",
            "subscribe",
            "observe",
            "notify"
        ]

        return keywords.contains { lowered.contains($0) } || node.parent?.is(FunctionCallExprSyntax.self) == true
    }

    private func nearestCallName(from node: some SyntaxProtocol) -> String? {
        var current = node.parent

        while let syntax = current {
            if let call = syntax.as(FunctionCallExprSyntax.self) {
                return trimmed(call.calledExpression.description)
            }
            current = syntax.parent
        }

        return nil
    }
}

final class AsyncClosureCaptureAnalyzer: SyntaxVisitor {
    private let outerMutableNames: Set<String>
    private(set) var capturedNames: Set<String> = []
    private var localNames: Set<String> = []
    private var scopeDepth = 0
    private(set) var sawAwait = false

    init(outerMutableNames: Set<String>) {
        self.outerMutableNames = outerMutableNames
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        scopeDepth += 1
        if scopeDepth > 1 {
            return .skipChildren
        }
        return .visitChildren
    }

    override func visitPost(_ node: ClosureExprSyntax) {
        scopeDepth -= 1
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        return .skipChildren
    }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        return .skipChildren
    }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        for binding in node.bindings {
            if let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text {
                localNames.insert(identifier)
            }
        }
        return .visitChildren
    }

    override func visit(_ node: AwaitExprSyntax) -> SyntaxVisitorContinueKind {
        sawAwait = true
        return .visitChildren
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        let name = node.baseName.text
        guard outerMutableNames.contains(name) else { return .visitChildren }
        guard !localNames.contains(name) else { return .visitChildren }
        capturedNames.insert(name)
        return .visitChildren
    }
}

final class DataFlowVisitor: SyntaxVisitor {
    private let resolver: SourceResolver
    private(set) var violations: [Violation] = []
    private var scopes: [Scope] = [Scope()]

    init(resolver: SourceResolver) {
        self.resolver = resolver
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        pushScope()
        addFunctionParameters(node.signature.parameterClause.parameters)
        return .visitChildren
    }

    override func visitPost(_ node: FunctionDeclSyntax) {
        popScope()
    }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        pushScope()
        addFunctionParameters(node.signature.parameterClause.parameters)
        return .visitChildren
    }

    override func visitPost(_ node: InitializerDeclSyntax) {
        popScope()
    }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        if let boundaryName = asyncBoundaryName(for: node) {
            let analyzer = AsyncClosureCaptureAnalyzer(outerMutableNames: allOuterMutableNames())
            analyzer.walk(node)

            for name in analyzer.capturedNames.sorted() {
                let detail = analyzer.sawAwait
                    ? "after suspension points, which makes the value harder to reason about."
                    : "which can lead to stale reads or race-prone state sharing."
                violations.append(
                    Violation(
                        kind: "data-flow",
                        message: "Async closure passed to \(boundaryName) captures mutable outer state '\(name)' \(detail)",
                        line: resolver.line(of: node),
                        severity: "warning"
                    )
                )
            }
        }

        pushScope()
        return .visitChildren
    }

    override func visitPost(_ node: ClosureExprSyntax) {
        popScope()
    }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        let isMutable = node.bindingSpecifier.text == "var"
        guard scopes.count > 1 else { return .visitChildren }

        for binding in node.bindings {
            if let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text, isMutable {
                scopes[scopes.count - 1].mutableNames.insert(identifier)
            }
        }

        return .visitChildren
    }

    private func pushScope() {
        scopes.append(Scope())
    }

    private func popScope() {
        if scopes.count > 1 {
            scopes.removeLast()
        }
    }

    private func addFunctionParameters(_ parameters: FunctionParameterListSyntax) {
        for parameter in parameters {
            let name = parameter.secondName?.text ?? parameter.firstName.text
            scopes[scopes.count - 1].mutableNames.insert(name)
        }
    }

    private func allOuterMutableNames() -> Set<String> {
        scopes.reduce(into: Set<String>()) { partialResult, scope in
            partialResult.formUnion(scope.mutableNames)
        }
    }

    private func asyncBoundaryName(for node: ClosureExprSyntax) -> String? {
        guard let callName = nearestCallName(from: node) else { return nil }
        let lowered = callName.lowercased()
        let keywords = ["task", "async", "detached", "completion", "handler", "dispatchqueue", "urlsession"]
        return keywords.contains(where: { lowered.contains($0) }) ? callName : nil
    }

    private func nearestCallName(from node: some SyntaxProtocol) -> String? {
        var current = node.parent

        while let syntax = current {
            if let call = syntax.as(FunctionCallExprSyntax.self) {
                return trimmed(call.calledExpression.description)
            }
            current = syntax.parent
        }

        return nil
    }
}

final class ActorIsolationVisitor: SyntaxVisitor {
    private let resolver: SourceResolver
    private let symbols: SymbolIndex
    private(set) var violations: [Violation] = []
    private var scopes: [Scope] = [Scope()]
    private var actorContext: [String] = []
    private var detachedTaskDepth = 0

    init(resolver: SourceResolver, symbols: SymbolIndex) {
        self.resolver = resolver
        self.symbols = symbols
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        actorContext.append(node.name.text)
        pushScope()
        return .visitChildren
    }

    override func visitPost(_ node: ActorDeclSyntax) {
        popScope()
        actorContext.removeLast()
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        pushScope()
        addFunctionParameters(node.signature.parameterClause.parameters)
        return .visitChildren
    }

    override func visitPost(_ node: FunctionDeclSyntax) {
        popScope()
    }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        pushScope()
        addFunctionParameters(node.signature.parameterClause.parameters)
        return .visitChildren
    }

    override func visitPost(_ node: InitializerDeclSyntax) {
        popScope()
    }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        if (asyncBoundaryName(for: node) ?? "").lowercased().contains("detached") {
            detachedTaskDepth += 1
        }

        pushScope()
        return .visitChildren
    }

    override func visitPost(_ node: ClosureExprSyntax) {
        popScope()

        if (asyncBoundaryName(for: node) ?? "").lowercased().contains("detached") {
            detachedTaskDepth -= 1
        }
    }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        for binding in node.bindings {
            guard let identifier = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else {
                continue
            }

            if let actorType = inferActorType(for: binding) {
                scopes[scopes.count - 1].actorBindings[identifier] = actorType
            }
        }

        return .visitChildren
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        guard let memberAccess = node.calledExpression.as(MemberAccessExprSyntax.self),
              let base = memberAccess.base,
              let actorType = actorType(for: base)
        else {
            return .visitChildren
        }

        guard shouldValidateActorAccess(base: base, actorType: actorType) else {
            return .visitChildren
        }

        if !isAwaited(node) {
            let memberName = memberAccess.declName.baseName.text
            violations.append(
                Violation(
                    kind: "actor-isolation",
                    message: "Call to actor-isolated member '\(memberName)' on '\(trimmed(base.description))' is missing 'await'.",
                    line: resolver.line(of: node),
                    severity: "warning"
                )
            )
        }

        return .visitChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        guard node.parent?.is(FunctionCallExprSyntax.self) != true else { return .visitChildren }
        guard let base = node.base, let actorType = actorType(for: base) else { return .visitChildren }
        guard shouldValidateActorAccess(base: base, actorType: actorType) else { return .visitChildren }

        if !isAwaited(node) {
            violations.append(
                Violation(
                    kind: "actor-isolation",
                    message: "Access to actor-isolated member '\(node.declName.baseName.text)' on '\(trimmed(base.description))' is missing 'await'.",
                    line: resolver.line(of: node),
                    severity: "warning"
                )
            )
        }

        return .visitChildren
    }

    private func pushScope() {
        scopes.append(Scope())
    }

    private func popScope() {
        if scopes.count > 1 {
            scopes.removeLast()
        }
    }

    private func addFunctionParameters(_ parameters: FunctionParameterListSyntax) {
        for parameter in parameters {
            let name = parameter.secondName?.text ?? parameter.firstName.text
            let type = trimmed(parameter.type.description)
            if symbols.actorTypes.contains(type) {
                scopes[scopes.count - 1].actorBindings[name] = type
            }
        }
    }

    private func inferActorType(for binding: PatternBindingSyntax) -> String? {
        if let typeAnnotation = binding.typeAnnotation {
            let explicitType = trimmed(typeAnnotation.type.description)
            if symbols.actorTypes.contains(explicitType) {
                return explicitType
            }
        }

        if let call = binding.initializer?.value.as(FunctionCallExprSyntax.self) {
            let typeName = trimmed(call.calledExpression.description)
            if symbols.actorTypes.contains(typeName) {
                return typeName
            }
        }

        return nil
    }

    private func actorType(for expression: ExprSyntax) -> String? {
        let text = trimmed(expression.description)

        if text == "self" {
            return actorContext.last
        }

        for scope in scopes.reversed() {
            if let actorType = scope.actorBindings[text] {
                return actorType
            }
        }

        return nil
    }

    private func shouldValidateActorAccess(base: ExprSyntax, actorType: String) -> Bool {
        let baseText = trimmed(base.description)

        if baseText == "self" && actorContext.last == actorType && detachedTaskDepth == 0 {
            return false
        }

        return true
    }

    private func isAwaited(_ node: some SyntaxProtocol) -> Bool {
        var current = node.parent

        while let syntax = current {
            if syntax.is(AwaitExprSyntax.self) {
                return true
            }
            if syntax.is(CodeBlockItemSyntax.self) {
                return false
            }
            current = syntax.parent
        }

        return false
    }

    private func asyncBoundaryName(for node: ClosureExprSyntax) -> String? {
        var current = node.parent

        while let syntax = current {
            if let call = syntax.as(FunctionCallExprSyntax.self) {
                return trimmed(call.calledExpression.description)
            }
            current = syntax.parent
        }

        return nil
    }
}

final class OpenAISuggester {
    private let apiKey: String
    private let model: String

    init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard environment["CODEREVIEWER_ENABLE_LLM"] == "1" else { return nil }
        guard let apiKey = environment["OPENAI_API_KEY"], !apiKey.isEmpty else { return nil }

        self.apiKey = apiKey
        self.model = environment["OPENAI_MODEL"] ?? "gpt-5.2"
    }

    func suggest(forFile filePath: String, source: String, staticViolations: [Violation]) -> [Violation] {
        guard source.count < 14_000 else { return [] }

        let prompt = buildPrompt(filePath: filePath, source: source, staticViolations: staticViolations)
        guard let responseText = requestSuggestions(prompt: prompt) else { return [] }

        return responseText
            .split(separator: "\n")
            .compactMap(parseSuggestion)
    }

    private func buildPrompt(filePath: String, source: String, staticViolations: [Violation]) -> String {
        let staticSummary = staticViolations.isEmpty
            ? "No static findings."
            : staticViolations
                .sorted { $0.line < $1.line }
                .map { "line \($0.line): [\($0.kind)] \($0.message)" }
                .joined(separator: "\n")

        return """
        Review this Swift file and produce up to 3 targeted suggestions.
        Return plain text only.
        Each line must follow exactly this format:
        line_number|short suggestion
        Use line 0 for file-wide suggestions.

        File: \(filePath)

        Existing static findings:
        \(staticSummary)

        Swift source:
        \(source)
        """
    }

    private func requestSuggestions(prompt: String) -> String? {
        guard let url = URL(string: "https://api.openai.com/v1/responses") else { return nil }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let payload: [String: Any] = [
            "model": model,
            "instructions": "You are a precise Swift code reviewer. Reply with the requested plain-text lines only.",
            "input": prompt
        ]

        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        request.httpBody = body

        let semaphore = DispatchSemaphore(value: 0)
        var responseData: Data?

        URLSession.shared.dataTask(with: request) { data, _, error in
            if error == nil {
                responseData = data
            }
            semaphore.signal()
        }.resume()

        let waitResult = semaphore.wait(timeout: .now() + 20)
        guard waitResult == .success, let responseData else { return nil }

        return parseOutputText(from: responseData)
    }

    private func parseOutputText(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let outputs = object["output"] as? [[String: Any]]
        else {
            return nil
        }

        let fragments = outputs.compactMap { item -> String? in
            guard let content = item["content"] as? [[String: Any]] else { return nil }
            let pieces = content.compactMap { chunk -> String? in
                guard let type = chunk["type"] as? String, type == "output_text" else { return nil }
                return chunk["text"] as? String
            }
            return pieces.isEmpty ? nil : pieces.joined(separator: "\n")
        }

        return fragments.isEmpty ? nil : fragments.joined(separator: "\n")
    }

    private func parseSuggestion(line: Substring) -> Violation? {
        let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let lineNumber = Int(parts[0].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }

        return Violation(
            kind: "llm-suggestion",
            message: parts[1].trimmingCharacters(in: .whitespacesAndNewlines),
            line: lineNumber,
            severity: "note"
        )
    }
}

struct Analyzer {
    let filePath: String
    let source: String
    let tree: SourceFileSyntax
    let resolver: SourceResolver
    let symbols: SymbolIndex
    let suggester: OpenAISuggester?

    init(filePath: String, source: String, suggester: OpenAISuggester?) {
        self.filePath = filePath
        self.source = source
        self.tree = Parser.parse(source: source)
        self.resolver = SourceResolver(fileName: filePath, tree: tree)

        let collector = SymbolCollector()
        collector.walk(tree)
        self.symbols = SymbolIndex(actorTypes: collector.actorTypes)
        self.suggester = suggester
    }

    func run() -> [Violation] {
        let weakSelfVisitor = WeakSelfVisitor(resolver: resolver)
        weakSelfVisitor.walk(tree)

        let dataFlowVisitor = DataFlowVisitor(resolver: resolver)
        dataFlowVisitor.walk(tree)

        let actorIsolationVisitor = ActorIsolationVisitor(resolver: resolver, symbols: symbols)
        actorIsolationVisitor.walk(tree)

        var findings = weakSelfVisitor.violations + dataFlowVisitor.violations + actorIsolationVisitor.violations

        if let suggester {
            findings += suggester.suggest(forFile: filePath, source: source, staticViolations: findings)
        }

        return findings.sorted {
            if $0.line == $1.line {
                return $0.kind < $1.kind
            }
            return $0.line < $1.line
        }
    }
}

func analyze(file: String, outputFile: String?, suggester: OpenAISuggester?) {
    do {
        let source = try String(contentsOfFile: file)
        let analyzer = Analyzer(filePath: file, source: source, suggester: suggester)
        let findings = analyzer.run()

        for finding in findings {
            print("\(file):\(finding.line): \(finding.severity): [\(finding.kind)] \(finding.message)")
        }

        if let outputFile {
            let outputURL = URL(fileURLWithPath: outputFile)
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )

            let summary = findings.isEmpty
                ? "No issues found\n"
                : findings
                    .map { "\($0.line): [\($0.kind)] \($0.message)" }
                    .joined(separator: "\n") + "\n"

            try summary.write(to: outputURL, atomically: true, encoding: .utf8)
        }
    } catch {
        fputs("Failed to analyze \(file): \(error)\n", stderr)
    }
}

func trimmed(_ text: String) -> String {
    text.replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\t", with: " ")
        .split(separator: " ")
        .joined(separator: " ")
}

let args = Array(CommandLine.arguments.dropFirst())
let suggester = OpenAISuggester()

for index in stride(from: 0, to: args.count, by: 2) {
    let file = args[index]
    let outputFile = index + 1 < args.count ? args[index + 1] : nil
    analyze(file: file, outputFile: outputFile, suggester: suggester)
}
