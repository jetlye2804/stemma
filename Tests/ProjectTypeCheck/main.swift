// ProjectType classifier check. Run from repo root:
//   swiftc -o /tmp/ptcheck Stemma/Core/{Shell,Git,GH}.swift Stemma/Features/AddRepo/{ProjectType,AddRepoSupport}.swift Tests/ProjectTypeCheck/main.swift && /tmp/ptcheck [repoDir...]
// With arguments, also prints the detected type of each (read-only) repo.
import AppKit

func check(_ c: Bool, _ msg: String, line: Int = #line) { if !c { print("FAIL line \(line): \(msg)"); exit(1) } }
func t(_ files: [String], _ contents: [String: String] = [:]) -> ProjectType { ProjectType.classify(files: files) { contents[$0] } }

check(t(["pubspec.yaml", "ios/Runner.xcodeproj/project.pbxproj", "android/build.gradle", "android/app/src/main/AndroidManifest.xml"],
        ["pubspec.yaml": "dependencies:\n  flutter:\n    sdk: flutter"]) == .flutter, "flutter beats ios/android")
check(t(["package.json", "ios/App.xcodeproj/x"], ["package.json": "{\"dependencies\":{\"react-native\":\"1\",\"react\":\"1\"}}"]) == .reactNative, "RN")
check(t(["artisan", "composer.json", "package.json"], ["composer.json": "{\"require\":{\"laravel/framework\":\"^11\"}}"]) == .laravel, "laravel")
check(t(["composer.json"], ["composer.json": "{}"]) == .php, "php")
check(t(["wp-config.php", "composer.json"], ["composer.json": "{}"]) == .wordpress, "wp config")
check(t(["style.css", "functions.php"], ["style.css": "/*\nTheme Name: X\n*/"]) == .wordpress, "wp theme")
check(t(["my-plugin.php"], ["my-plugin.php": "<?php\n/* Plugin Name: Foo */"]) == .wordpress, "wp plugin")
check(t(["package.json"], ["package.json": "{\"dependencies\":{\"@nestjs/core\":\"1\"}}"]) == .nest, "nest")
check(t(["package.json"], ["package.json": "{\"dependencies\":{\"next\":\"1\",\"react\":\"1\"}}"]) == .next, "next over react")
check(t(["package.json"], ["package.json": "{\"dependencies\":{\"nuxt\":\"1\",\"vue\":\"1\"}}"]) == .nuxt, "nuxt over vue")
check(t(["package.json"], ["package.json": "{\"dependencies\":{\"vue\":\"1\"}}"]) == .vue, "vue")
check(t(["package.json"], ["package.json": "{\"dependencies\":{\"react\":\"1\"}}"]) == .react, "react")
check(t(["package.json"], ["package.json": "{\"dependencies\":{\"@angular/core\":\"1\"}}"]) == .angular, "angular")
check(t(["package.json"], ["package.json": "{\"devDependencies\":{\"svelte\":\"1\"}}"]) == .svelte, "svelte")
check(t(["package.json"], ["package.json": "{}"]) == .node, "node")
check(t(["App.xcodeproj/project.pbxproj", "package.json"], ["package.json": "{}"]) == .ios, "ios over node")
check(t(["Package.swift"]) == .swift, "swiftpm")
check(t(["build.gradle.kts", "app/src/main/AndroidManifest.xml"]) == .android, "android")
check(t(["build.gradle"]) == .java, "gradle java")
check(t(["pom.xml"]) == .java, "maven")
check(t(["manage.py", "requirements.txt"]) == .django, "django")
check(t(["requirements.txt"], ["requirements.txt": "requests"]) == .python, "python")
check(t(["go.mod"]) == .go, "go")
check(t(["Cargo.toml"]) == .rust, "rust")
check(t(["Gemfile", "config/application.rb"], ["Gemfile": "gem 'rails'"]) == .rails, "rails")
check(t(["Gemfile"], ["Gemfile": "gem 'rake'"]) == .ruby, "ruby")
check(t(["App.sln"]) == .dotnet, "dotnet")
check(t(["Dockerfile"]) == .docker, "docker")
check(t(["README.md"]) == .unknown, "unknown")
check(t(["backend/package.json"], ["backend/package.json": "{\"dependencies\":{\"@nestjs/core\":\"1\"}}"]) == .nest, "one level down")

// AddRepoSupport
check(AddRepoSupport.cloneURL(from: " owner/repo ") == "https://github.com/owner/repo.git", "shorthand")
check(AddRepoSupport.cloneURL(from: "git@github.com:o/r.git") == "git@github.com:o/r.git", "ssh passthrough")
check(AddRepoSupport.cloneURL(from: "/tmp/x/origin.git") == "/tmp/x/origin.git", "path passthrough")
check(AddRepoSupport.cloneURL(from: "/tmp/with space/o.git") == "/tmp/with space/o.git", "path with spaces")
check(AddRepoSupport.cloneURL(from: "~/x")?.hasPrefix("/") == true, "tilde expands")
check(AddRepoSupport.cloneURL(from: "--upload-pack=evil") == nil && AddRepoSupport.cloneURL(from: "-x/y") == nil, "leading dash rejected")
check(AddRepoSupport.cloneArguments(url: "u", dest: "d") == ["clone", "--progress", "--", "u", "d"], "clone args")
check(AddRepoSupport.cloneURL(from: "owner/repo", ssh: true) == "git@github.com:owner/repo.git", "shorthand ssh")
check(AddRepoSupport.cloneArguments(url: "git@github.com:o/r.git", dest: "d").prefix(2) == ["-c", "core.sshCommand=ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new"], "ssh clone is non-interactive")
check(AddRepoSupport.cloneURL(from: "nonsense") == nil && AddRepoSupport.cloneURL(from: "") == nil, "invalid url")
check(AddRepoSupport.folderName(forCloneURL: "https://github.com/o/my-repo.git") == "my-repo", "folder https")
check(AddRepoSupport.folderName(forCloneURL: "git@github.com:o/r2.git") == "r2", "folder ssh")
check(AddRepoSupport.parseProgress("Receiving objects:  50% (10/20), 1.2 MiB | 2 MiB/s")?.fraction == 0.4, "receiving 50%")
check(AddRepoSupport.parseProgress("remote: Resolving deltas: 100% (3/3)")?.fraction == 1.0 || AddRepoSupport.parseProgress("Resolving deltas: 100% (3/3), done.")?.fraction == 1.0, "resolving")
check(AddRepoSupport.parseProgress("Cloning into 'x'...") == nil, "non-progress line")
do {
    let p = AddRepoSupport.parseProgress("Receiving objects:  50% (10/20), 1.50 MiB | 2.00 MiB/s")
    check(p?.percent?.contains("50") == true, "percent")
    let mb = ByteCountFormatter.string(fromByteCount: 1_572_864, countStyle: .file)
    check(p?.transfer?.hasPrefix(mb + " · ") == true && p?.transfer?.contains("/s") == true, "received size, then speed")
    check(p?.summary(withTransfer: true).contains(mb) == true && p?.summary(withTransfer: false).contains(mb) == false, "summary with and without size")
    check(AddRepoSupport.parseProgress("remote: Counting objects: 100% (5/5), done.")?.transfer == nil, "no size on a count line")
    check(AddRepoSupport.parseProgress("Writing objects: 100% (3/3), 300 bytes | 300.00 KiB/s, done.")?.transfer != nil, "push line")
    check(AddRepoSupport.parseProgress("Delta compression using up to 8 threads") == nil && AddRepoSupport.parseProgress("To github.com:o/r.git") == nil, "push non-progress lines")
}
check(AddRepoSupport.publishArguments(name: "n", isPrivate: true, description: "")
      == ["repo", "create", "n", "--private", "--source=.", "--remote=origin", "--push"], "publish private args")
check(AddRepoSupport.publishArguments(name: "n", isPrivate: false, description: " d ").suffix(3) == ["--push", "--description", "d"]
      && AddRepoSupport.publishArguments(name: "n", isPrivate: false, description: "d").contains("--public"), "publish public args")
check(AddRepoSupport.validName("ok-name") && !AddRepoSupport.validName("a/b") && !AddRepoSupport.validName(""), "valid names")

// deps come from dependencies/devDependencies only; Laravel beats a Vite/React frontend
check(t(["package.json"], ["package.json": "{\"scripts\":{\"a\":\"next build\"},\"peerDependencies\":{\"react\":\"1\"}}"]) == .node, "scripts/peerDeps ignored")
check(t(["artisan", "composer.json", "package.json"], ["composer.json": "{\"require\":{\"laravel/framework\":\"^11\"}}",
      "package.json": "{\"devDependencies\":{\"vite\":\"1\",\"react\":\"1\",\"vue\":\"1\"}}"]) == .laravel, "laravel + vite stays laravel")
check(t(["composer.json", "frontend/package.json", "artisan"], ["composer.json": "{\"require\":{\"laravel/framework\":\"1\"}}",
      "frontend/package.json": "{\"dependencies\":{\"react-native\":\"1\"}}"]) == .laravel, "laravel beats nested RN")
check(t(["app/build.gradle"], ["app/build.gradle": "apply plugin: 'com.android.application'"]) == .android, "android via gradle plugin")

check(t(["Package.swift", "Sources/A/a.swift"]) == .swift && t(["App.xcodeproj/project.pbxproj", "a.swift"]) == .ios, "swift package vs xcode project")
check(t(["build.gradle.kts", "src/main/kotlin/A.kt"]) == .kotlin && t(["pom.xml", "src/A.java"]) == .java, "kotlin vs java")
check(t(["src/a.m", "src/a.h"]) == .objc && t(["solve.m"]) == .unknown && t(["scripts/a.swift"]) == .swift, "language by extension")

check(t(["package.json", "tsconfig.json"]) == .typescript && t(["package.json"], ["package.json": "{\"devDependencies\":{\"typescript\":\"5\"}}"]) == .typescript
      && t(["package.json", "index.js"]) == .node && t(["src/a.ts"]) == .typescript && t(["a.js"]) == .javascript, "typescript / javascript")

check(t(["pubspec.yaml"], ["pubspec.yaml": "name: a"]) == .dart && t(["bin/a.dart"]) == .dart
      && t(["pubspec.yaml"], ["pubspec.yaml": "flutter:\n  sdk: flutter"]) == .flutter, "dart vs flutter")

func pkg(_ dep: String, _ more: [String] = []) -> ProjectType { t(["package.json"] + more, ["package.json": "{\"dependencies\":{\"\(dep)\":\"1\",\"react\":\"1\"}}"]) }
check(pkg("@ionic/react") == .ionic && pkg("@capacitor/core") == .ionic && pkg("electron") == .electron && pkg("astro") == .astro
      && pkg("@strapi/strapi") == .strapi, "ionic / electron / astro / strapi beat react")
check(t(["package.json", "tsconfig.json"], ["package.json": "{\"dependencies\":{\"express\":\"4\"}}"]) == .express
      && t(["package.json", "bun.lockb"], ["package.json": "{}"]) == .bun && t(["deno.json", "main.ts"]) == .deno, "express / bun / deno")
check(t(["composer.json"], ["composer.json": "{\"require\":{\"symfony/framework-bundle\":\"7\"}}"]) == .symfony
      && t(["composer.json"], ["composer.json": "{\"require\":{\"codeigniter4/framework\":\"4\"}}"]) == .codeigniter, "symfony / codeigniter")
check(t(["requirements.txt"], ["requirements.txt": "FastAPI==0.1"]) == .fastapi && t(["pyproject.toml"], ["pyproject.toml": "flask"]) == .flask
      && t(["manage.py", "requirements.txt"], ["requirements.txt": "flask"]) == .django, "fastapi / flask, django first")
check(t(["pom.xml"], ["pom.xml": "<artifactId>spring-boot-starter</artifactId>"]) == .spring && t(["mix.exs"]) == .elixir && t(["build.sbt"]) == .scala, "spring / elixir / scala")
check(t(["ProjectSettings/ProjectVersion.txt", "Assets/A.cs", "A.sln"]) == .unity && t(["project.godot"]) == .godot
      && t(["layout/theme.liquid", "package.json"], ["package.json": "{}"]) == .shopify, "unity / godot / shopify")
check(t(["hugo.toml", "package.json"], ["package.json": "{}"]) == .hugo && t(["_config.yml", "Gemfile"], ["Gemfile": "gem 'jekyll'"]) == .jekyll
      && t(["Chart.yaml", "templates/a.yaml"]) == .helm && t(["main.tf", "deploy.sh"]) == .terraform, "hugo / jekyll / helm / terraform")
check(t(["index.html", "app.js", "b.js", "Dockerfile"]) == .html && t(["a.c", "a.h", "Makefile"]) == .c && t(["a.cpp", "b.cpp", "legacy.c"]) == .cpp
      && t(["a.cs"]) == .csharp && t(["deploy.sh", "Dockerfile"]) == .shell && t(["B.kt", "C.kt", "x.sh"]) == .kotlin, "language by file count")
check(t(["a.swift", "b.m", "c.m", "c.h"]) == .objc && t(["a.swift", "b.swift", "c.m", "c.h"]) == .swift, "mixed swift / objc by count")

// every type but .unknown has a bundled logo (run from the repo root)
let all = ProjectType.allCases
for p in all where p != .unknown {
    check(FileManager.default.fileExists(atPath: "Stemma/Assets.xcassets/ProjectType/\(p.rawValue).imageset/\(p.rawValue).svg"), "missing logo \(p.rawValue)")
}
check(Set(all.map(\.title)).count == all.count, "titles distinct")
check((try? JSONDecoder().decode([ProjectType].self, from: Data("[\"bogus\",\"go\"]".utf8))) == [.unknown, .go], "tolerant decode")

// end to end on a throwaway repo whose default branch (main) differs from the checked-out branch
let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("ptcheck-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }
let g = GitClient(root)
try await g.run("init", "-q", "-b", "main")
try await g.run("config", "user.name", "T"); try await g.run("config", "user.email", "t@e.com")
try "{\"dependencies\":{\"@nestjs/core\":\"1\"}}\n".write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "x")
try await g.run("checkout", "-q", "-b", "feature"); try await g.run("rm", "-q", "package.json"); try await g.run("commit", "-q", "-m", "rm")
check(await ProjectType.detect(g) == .nest, "detect reads default branch, not HEAD")

// big tree must not hide root markers; defaultRef fallbacks; readBlobs missing / binary / tree
try FileManager.default.createDirectory(at: root.appendingPathComponent("aaa"), withIntermediateDirectories: true)
for i in 0..<3000 { try "x".write(to: root.appendingPathComponent("aaa/f\(i).txt"), atomically: false, encoding: .utf8) }
try Data([0, 255, 10, 0, 13]).write(to: root.appendingPathComponent("bin.dat"))
try await g.run("checkout", "-q", "main")
try "{\"dependencies\":{\"@nestjs/core\":\"1\"}}\n".write(to: root.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
try await g.run("add", "-A"); try await g.run("commit", "-q", "-m", "big")
check(await ProjectType.detect(g) == .nest, "root marker found next to a huge dir")
let blobs = await ProjectType.readBlobs(g, ref: "main", paths: ["nope.txt", "bin.dat", "aaa", "package.json"])
check(blobs["nope.txt"] == nil && blobs["aaa"] == nil && blobs["bin.dat"] != nil && blobs["package.json"]?.contains("nestjs") == true, "readBlobs handles missing, tree, binary")
check(await ProjectType.defaultRef(g) == "main", "defaultRef main")
try await g.run("branch", "-q", "-m", "main", "master")
check(await ProjectType.defaultRef(g) == "master", "defaultRef master")
try await g.run("branch", "-q", "-m", "master", "trunk")
check(await ProjectType.defaultRef(g) == "HEAD", "defaultRef falls back to HEAD")
try await g.run("branch", "-q", "-m", "trunk", "main")
try await g.run("update-ref", "refs/remotes/origin/dev", "HEAD"); try await g.run("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/dev")
check(await ProjectType.defaultRef(g) == "origin/dev", "defaultRef prefers origin/HEAD")

for dir in CommandLine.arguments.dropFirst() {
    print("\((dir as NSString).lastPathComponent): \(await ProjectType.detect(GitClient(URL(fileURLWithPath: dir))).title)")
}
print("ProjectTypeCheck OK")
