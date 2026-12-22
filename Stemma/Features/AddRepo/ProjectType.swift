import AppKit

/// Project type of a repository, detected from the default branch's files (never the working copy).
enum ProjectType: String, Codable, Sendable, CaseIterable {
    case unknown
    case ios, android, flutter, reactNative
    case laravel, wordpress, php
    case nest, next, nuxt, vue, react, angular, svelte, node
    case django, python, go, rust, rails, ruby, dotnet, java, docker
    case swift, kotlin, objc, typescript, javascript, dart
    case express, astro, electron, ionic, strapi, symfony, codeigniter, fastapi, flask, spring
    case html, c, cpp, csharp, shell, elixir, scala, deno, bun
    case terraform, helm, unity, godot, hugo, jekyll, shopify

    var title: String {
        switch self {
        case .unknown: String(localized: "Repository", comment: "Generic project type name")
        case .ios: "iOS / Apple"
        case .android: "Android"
        case .flutter: "Flutter"
        case .reactNative: "React Native"
        case .laravel: "Laravel"
        case .wordpress: "WordPress"
        case .php: "PHP"
        case .nest: "NestJS"
        case .next: "Next.js"
        case .nuxt: "Nuxt"
        case .vue: "Vue"
        case .react: "React"
        case .angular: "Angular"
        case .svelte: "Svelte"
        case .node: "Node.js"
        case .django: "Django"
        case .python: "Python"
        case .go: "Go"
        case .rust: "Rust"
        case .rails: "Ruby on Rails"
        case .ruby: "Ruby"
        case .dotnet: ".NET"
        case .java: "Java"
        case .docker: "Docker"
        case .swift: "Swift"
        case .kotlin: "Kotlin"
        case .objc: "Objective-C"
        case .typescript: "TypeScript"
        case .javascript: "JavaScript"
        case .dart: "Dart"
        case .express: "Express"
        case .astro: "Astro"
        case .electron: "Electron"
        case .ionic: "Ionic / Capacitor"
        case .strapi: "Strapi"
        case .symfony: "Symfony"
        case .codeigniter: "CodeIgniter"
        case .fastapi: "FastAPI"
        case .flask: "Flask"
        case .spring: "Spring Boot"
        case .html: "HTML"
        case .c: "C"
        case .cpp: "C++"
        case .csharp: "C#"
        case .shell: "Shell"
        case .elixir: "Elixir"
        case .scala: "Scala"
        case .deno: "Deno"
        case .bun: "Bun"
        case .terraform: "Terraform"
        case .helm: "Helm"
        case .unity: "Unity"
        case .godot: "Godot"
        case .hugo: "Hugo"
        case .jekyll: "Jekyll"
        case .shopify: "Shopify"
        }
    }

    /// Brand logo (multicolour SVG from the asset catalog) fitted into a `side`-pt square. A template folder symbol for `.unknown` (tint it with `.secondaryLabelColor`).
    func icon(side: CGFloat) -> NSImage {
        guard let logo = NSImage(named: "ProjectType/\(rawValue)"), logo.size.height > 0 else {
            return NSImage(systemSymbolName: "folder", accessibilityDescription: title) ?? NSImage()
        }
        let scale = side / max(logo.size.width, logo.size.height)
        // drawn at display time, so the Light/Dark variant follows the view's appearance
        let image = NSImage(size: NSSize(width: logo.size.width * scale, height: logo.size.height * scale), flipped: false) { rect in
            logo.draw(in: rect)
            return true
        }
        image.accessibilityDescription = title
        return image
    }

    /// Unknown raw values (e.g. a case removed later) decode as .unknown instead of failing.
    init(from decoder: Decoder) throws {
        self = ProjectType(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
    }

    // MARK: - Detection

    /// Detects from the default branch (origin/HEAD -> main -> master -> HEAD) without touching the working copy.
    nonisolated static func detect(_ git: GitClient) async -> ProjectType {
        guard let ref = await defaultRef(git) else { return .unknown }
        let t = await detect(git, ref: ref)
        // Default branch can be a bare stub (e.g. docs only) while the checked-out branch has the code.
        return t == .unknown && ref != "HEAD" ? await detect(git, ref: "HEAD") : t
    }

    nonisolated static func detect(_ git: GitClient, ref: String) async -> ProjectType {
        let files = await listFiles(git, ref: ref)
        guard !files.isEmpty else { return .unknown }
        let texts = await readBlobs(git, ref: ref, paths: wantedPaths(files))
        return classify(files: files) { texts[$0] }
    }

    private nonisolated static let skipDirs: Set<String> = ["node_modules", "vendor", "Pods", "build", ".git", ".dart_tool"]

    /// Root entries plus the entries of each top-level directory (depth <= 2), without walking the whole tree.
    nonisolated static func listFiles(_ git: GitClient, ref: String) async -> [String] {
        guard let root = try? await git.run(["ls-tree", ref]) else { return [] }   // "<mode> <type> <oid>\t<name>"
        var files: [String] = []
        var dirs: [String] = []
        for line in root.split(separator: "\n") {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let name = String(line[line.index(after: tab)...])
            files.append(name)
            if line.contains(" tree "), !skipDirs.contains(name) { dirs.append(name) }
        }
        // ponytail: 80 top-level dirs max; markers deeper than two levels are not detected.
        for dir in dirs.prefix(80) {
            guard let out = try? await git.run(["ls-tree", "--name-only", "\(ref):\(dir)"]) else { continue }
            files += out.split(separator: "\n").map { "\(dir)/\($0)" }
        }
        return files
    }

    nonisolated static func defaultRef(_ git: GitClient) async -> String? {
        var candidates: [String] = []
        if let head = try? await git.run(["symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD"]) {
            candidates.append(head.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        candidates += ["main", "master", "origin/main", "origin/master", "HEAD"]
        for c in candidates where !c.isEmpty {
            if let r = try? await git.runRaw(["rev-parse", "--verify", "-q", "\(c)^{commit}"]), r.status == 0 { return c }
        }
        return nil
    }

    private nonisolated static let wantedNames: Set<String> = [
        "package.json", "composer.json", "pubspec.yaml", "style.css", "Gemfile", "pom.xml", "build.gradle",
        "build.gradle.kts", "requirements.txt", "pyproject.toml", "manage.py",
    ]

    /// Files whose contents the classifier may read: marker files at depth <= 2 plus a few root PHP files.
    nonisolated static func wantedPaths(_ files: [String]) -> [String] {
        let marked = files.filter { $0.split(separator: "/").count <= 2 && wantedNames.contains(($0 as NSString).lastPathComponent) }
        let php = files.filter { !$0.contains("/") && $0.hasSuffix(".php") }.prefix(6)
        return Array((marked.sorted { $0.count < $1.count } + php).prefix(32))
    }

    /// One `git cat-file --batch` process for all paths. Output: "<oid> blob <size>\n<bytes>\n" or "<spec> missing\n".
    nonisolated static func readBlobs(_ git: GitClient, ref: String, paths: [String]) async -> [String: String] {
        guard !paths.isEmpty,
              let r = try? await git.runRaw(["cat-file", "--batch"], stdin: Data(paths.map { "\(ref):\($0)\n" }.joined().utf8)),
              r.status == 0 else { return [:] }
        var result: [String: String] = [:]
        let data = r.stdout
        var i = data.startIndex
        for path in paths {
            guard let nl = data[i...].firstIndex(of: 0x0A) else { break }
            let header = String(decoding: data[i..<nl], as: UTF8.self).split(separator: " ")
            i = data.index(after: nl)
            guard header.count == 3, let size = Int(header[2]),
                  let end = data.index(i, offsetBy: size, limitedBy: data.endIndex) else { continue }   // "<spec> missing" has no payload
            if header[1] == "blob" { result[path] = String(decoding: data[i..<end], as: UTF8.self) }
            i = end < data.endIndex ? data.index(after: end) : end   // skip payload (any type) + trailing newline
        }
        return result
    }

    /// Pure classifier: `files` = repo paths (git ls-tree -r), `read` = contents of a wanted path. Most specific wins.
    nonisolated static func classify(files: [String], read: (String) -> String?) -> ProjectType {
        let set = Set(files)
        func depth(_ p: String) -> Int { p.split(separator: "/").count }
        func named(_ n: String) -> [String] { files.filter { depth($0) <= 2 && ($0 as NSString).lastPathComponent == n } }
        func text(_ n: String) -> String { named(n).compactMap(read).joined(separator: "\n") }
        func has(_ n: String) -> Bool { !named(n).isEmpty }
        // a directory component with `suffix` in the first two levels (Foo.xcodeproj/..., app/Foo.xcworkspace/...)
        func anyDir(_ suffix: String) -> Bool {
            files.contains { p in
                let parts = p.split(separator: "/")
                return parts.count > 1 && parts.prefix(min(2, parts.count - 1)).contains { $0.hasSuffix(suffix) }
            }
        }

        let pubspec = text("pubspec.yaml"), composer = text("composer.json")
        // dependencies/devDependencies of the root package.json (else of the one-level-down ones)
        let pkgFiles = named("package.json").sorted { depth($0) < depth($1) }
        let pkgRoots = pkgFiles.contains("package.json") ? ["package.json"] : pkgFiles
        var deps = Set<String>()
        for f in pkgRoots {
            guard let t = read(f), let obj = try? JSONSerialization.jsonObject(with: Data(t.utf8)) as? [String: Any] else { continue }
            for k in ["dependencies", "devDependencies"] { deps.formUnion((obj[k] as? [String: Any])?.keys.map { $0 } ?? []) }
        }
        func dep(_ name: String) -> Bool { deps.contains(name) }

        if pubspec.contains("sdk: flutter") { return .flutter }
        if set.contains("ProjectSettings/ProjectVersion.txt") { return .unity }
        if set.contains("project.godot") { return .godot }
        if set.contains("layout/theme.liquid") { return .shopify }
        if set.contains("artisan") && composer.contains("laravel/framework") { return .laravel }
        if files.contains(where: { !$0.contains("/") && $0.hasPrefix("wp-config") && $0.hasSuffix(".php") })
            || files.contains(where: { $0.hasPrefix("wp-content/") || $0.hasPrefix("wp-includes/") })
            || text("style.css").contains("Theme Name:")
            || files.contains(where: { !$0.contains("/") && $0.hasSuffix(".php") && (read($0)?.contains("Plugin Name:") ?? false) }) {
            return .wordpress
        }
        if dep("react-native") || dep("expo") { return .reactNative }
        if dep("@capacitor/core") || deps.contains(where: { $0.hasPrefix("@ionic/") }) { return .ionic }
        if dep("electron") { return .electron }
        if composer.contains("laravel/framework") { return .laravel }
        if composer.contains("symfony/framework-bundle") { return .symfony }
        if composer.contains("codeigniter4/framework") || composer.contains("codeigniter/framework") { return .codeigniter }
        if has("composer.json") { return .php }
        if dep("@nestjs/core") { return .nest }
        if dep("@strapi/strapi") { return .strapi }
        if dep("astro") { return .astro }
        if dep("next") { return .next }
        if dep("nuxt") || dep("nuxt3") { return .nuxt }
        if dep("@angular/core") { return .angular }
        if dep("svelte") || dep("@sveltejs/kit") { return .svelte }
        if dep("vue") { return .vue }
        if dep("react") { return .react }
        if anyDir(".xcodeproj") || anyDir(".xcworkspace") { return .ios }
        if has("Package.swift") { return .swift }
        let gradle = files.contains { ($0 as NSString).lastPathComponent.hasPrefix("build.gradle") }
        let gradleText = text("build.gradle") + text("build.gradle.kts")
        if gradle && (files.contains(where: { $0.hasSuffix("AndroidManifest.xml") }) || gradleText.contains("com.android")) { return .android }
        if has("hugo.toml") || has("hugo.yaml") || has("hugo.json") { return .hugo }
        if set.contains("_config.yml") { return .jekyll }
        if has("deno.json") || has("deno.jsonc") { return .deno }
        if has("package.json") {
            if dep("express") { return .express }
            if has("tsconfig.json") || dep("typescript") { return .typescript }
            return has("bun.lockb") || has("bun.lock") || has("bunfig.toml") ? .bun : .node
        }
        if has("manage.py") || text("requirements.txt").lowercased().contains("django")
            || text("pyproject.toml").lowercased().contains("django") { return .django }
        let python = (text("requirements.txt") + text("pyproject.toml")).lowercased()
        if python.contains("fastapi") { return .fastapi }
        if python.contains("flask") { return .flask }
        if has("requirements.txt") || has("pyproject.toml") || set.contains("setup.py") || set.contains("Pipfile") { return .python }
        if has("pubspec.yaml") { return .dart }
        if set.contains("go.mod") { return .go }
        if set.contains("Cargo.toml") { return .rust }
        if has("mix.exs") { return .elixir }
        if has("build.sbt") { return .scala }
        if has("Gemfile") {
            return text("Gemfile").contains("rails") || set.contains("config/application.rb") ? .rails : .ruby
        }
        if files.contains(where: { depth($0) <= 2 && ($0.hasSuffix(".csproj") || $0.hasSuffix(".sln") || $0.hasSuffix(".fsproj")) }) { return .dotnet }
        func ext(_ e: String) -> Bool { files.contains { $0.hasSuffix(e) } }
        if has("pom.xml") || gradle || set.contains("settings.gradle") || set.contains("settings.gradle.kts") {
            if (text("pom.xml") + gradleText).contains("spring-boot") { return .spring }
            return ext(".kt") ? .kotlin : .java
        }
        if has("Chart.yaml") { return .helm }
        if files.contains(where: { depth($0) <= 2 && $0.hasSuffix(".tf") }) { return .terraform }
        // no manifest: a root index.html is a static site, else the language with the most source files
        if set.contains("index.html") { return .html }
        if has("tsconfig.json") { return .typescript }
        let languages: [(ProjectType, [String])] = [
            (.swift, ["swift"]), (.kotlin, ["kt"]), (.typescript, ["ts", "tsx"]), (.javascript, ["js", "mjs", "jsx"]), (.dart, ["dart"]),
            (.cpp, ["cpp", "cc", "cxx", "hpp"]), (.c, ["c"]), (.csharp, ["cs"]), (.objc, ["m", "mm"]), (.html, ["html"]), (.shell, ["sh", "bash", "zsh"]),
        ]
        var counts: [String: Int] = [:]
        for f in files { counts[(f as NSString).pathExtension, default: 0] += 1 }
        var best: (type: ProjectType, count: Int) = (.unknown, 0)
        for (type, exts) in languages {
            let n = exts.reduce(0) { $0 + (counts[$1] ?? 0) }
            // .m alone could be MATLAB, so Objective-C needs a header next to it
            if n > best.count, type != .objc || counts["h"] != nil { best = (type, n) }
        }
        if best.count > 0 { return best.type }
        if set.contains("Dockerfile") || set.contains("docker-compose.yml") || set.contains("compose.yaml") { return .docker }
        return .unknown
    }
}
