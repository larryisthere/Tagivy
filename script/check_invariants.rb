#!/usr/bin/env ruby
# frozen_string_literal: true

# Project facts that are not runtime behaviour, locked as executable checks.
# Run: ruby script/check_invariants.rb   (CI and `fastlane mac test` run it too)

require "json"

Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8

ROOT = File.expand_path("..", __dir__)
SOURCE_DIRECTORIES = %w[App Core Features].freeze

$failures = []

def check(fact)
  problems = Array(yield).compact
  if problems.empty?
    puts "ok   #{fact}"
  else
    puts "FAIL #{fact}"
    problems.each { |problem| puts "       #{problem}" }
    $failures << fact
  end
end

def read(relative_path)
  File.read(File.join(ROOT, relative_path))
end

def swift_sources
  SOURCE_DIRECTORIES.flat_map { |directory| Dir.glob(File.join(ROOT, directory, "**", "*.swift")) }.sort.map do |path|
    relative = path.delete_prefix("#{ROOT}/")
    code = File.read(path).lines.map { |line| line.sub(%r{^\s*//.*}, "") }.join
    [relative, code]
  end
end

def offenders(pattern, allowed: [])
  swift_sources.filter_map do |path, code|
    next if allowed.include?(path)
    lines = code.lines.each_with_index.select { |line, _| line.match?(pattern) }
    lines.map { |line, index| "#{path}:#{index + 1}: #{line.strip}" } unless lines.empty?
  end.flatten
end

# Sandbox: user-selected files (read-write, for exports the user saves) and app-scoped bookmarks, plus
# Sparkle's installer mach services, and outgoing connections for Apple services only (see the network
# check below). Sparkle's own Downloader XPC service fetches the appcast and updates.
SPARKLE_MACH_SERVICES = %w[$(PRODUCT_BUNDLE_IDENTIFIER)-spks $(PRODUCT_BUNDLE_IDENTIFIER)-spki].freeze

check("App entitlements are only sandbox, user-selected read-write files, app-scoped bookmarks, outgoing connections and Sparkle's installer") do
  entitlements = read("Config/VideoTagManager.entitlements")
  mach_lookup = "com.apple.security.temporary-exception.mach-lookup.global-name"
  services = entitlements[%r{<key>#{Regexp.escape(mach_lookup)}</key>\s*<array>(.*?)</array>}m, 1].to_s.scan(%r{<string>([^<]+)</string>}).flatten
  enabled = entitlements.scan(%r{<key>([^<]+)</key>\s*<true/>}).flatten.sort + (services.empty? ? [] : [mach_lookup])
  declared = entitlements.scan(%r{<key>([^<]+)</key>}).flatten.sort
  base = %w[com.apple.security.app-sandbox com.apple.security.files.bookmarks.app-scope com.apple.security.files.user-selected.read-write com.apple.security.network.client] + [mach_lookup]
  extra = declared - base
  problems = []
  problems << "missing #{base - enabled}" unless (base - enabled).empty?
  problems << "unexpected entitlements #{extra}" unless extra.empty?
  problems << "declared but not enabled #{declared - enabled}" unless (declared - enabled).empty?
  problems << "mach services #{services}, expected #{SPARKLE_MACH_SERVICES}" unless services == SPARKLE_MACH_SERVICES
  problems
end

# The app itself connects only to Apple: to download Apple Pro Video Formats when the user clicks Install,
# and Apple Maps for the Location map in Details.
NETWORK_CLIENTS = ["Core/Media/ProVideoFormatsInstaller.swift"].freeze
MAP_CLIENTS = ["Features/Library/InspectorViewController.swift"].freeze

check("App code connects only to Apple services, from the listed files") do
  problems = offenders(
    /\b(URLSession|NWConnection|NWListener|NWBrowser|WKWebView|CFSocket|CFStream|URLConnection)\b|^\s*import\s+(Network|WebKit)\b/,
    allowed: NETWORK_CLIENTS
  )
  problems += offenders(/\bMK[A-Z][A-Za-z]*View\b|^\s*import\s+MapKit\b/, allowed: MAP_CLIENTS)
  NETWORK_CLIENTS.each do |path|
    read(path).scan(%r{https?://([A-Za-z0-9.-]+)}).flatten.each do |host|
      problems << "#{path}: #{host} is not an Apple host" unless host.match?(/\A([a-z0-9-]+\.)*(apple\.com|cdn-apple\.com)\z/)
    end
  end
  problems
end

# Original videos are never modified. Code that writes, moves or deletes files must be listed here,
# and only for files the app itself owns or the user explicitly chose as a save destination.
FILE_WRITERS = [
  "App/EditorExportPresenter.swift", # export file at the location the user chose
  "Core/Database/DatabaseStore.swift", # library database directory
  "Core/Media/MediaProcessingService.swift", # thumbnail cache
  "Core/Media/ProVideoFormatsInstaller.swift" # Apple's installer, downloaded into the app's temporary folder
].freeze

check("Only listed writers touch the file system; nothing writes to original videos or Finder metadata") do
  offenders(
    /\.(removeItem|moveItem|trashItem|replaceItemAt|copyItem|linkItem|createSymbolicLink|createFile|createDirectory)\(|setResourceValues?\(|setExtendedAttribute|setxattr|removexattr|FileHandle\(forWriting|FileHandle\(forUpdating|\.write\(to:|NSWorkspace\.shared\.recycle/,
    allowed: FILE_WRITERS
  )
end

check("SwiftUI stays in lightweight auxiliary screens hosted from AppKit") do
  offenders(
    /^\s*import\s+SwiftUI\b/,
    allowed: [
      "App/ApplicationCoordinator.swift",
      "Features/Lock/LockView.swift",
      "Features/Settings/SettingsView.swift"
    ]
  )
end

# Alerts interrupt the user, so they are reserved for prompts that need a decision.
# Notices that need no decision use the shared transient notice instead.
ALERT_PRESENTERS = [
  "App/FolderImportMethodPresenter.swift", # folder import method
  "Core/FileAccess/LibraryAccessCoordinator.swift", # relink confirmation
  "Features/Library/InspectorViewController.swift", # remove unavailable videos
  "Features/Library/LibrarySplitViewController.swift", # smart filter save / leave / delete
  "Features/Library/SidebarViewController.swift", # name a new tag
  "Features/Library/VideoGridViewController.swift", # remove records
  "Features/Settings/ShortcutsSettingsViewController.swift" # replace a taken shortcut / restore defaults
].freeze

check("NSAlert is only for prompts that need a decision; notices use the shared transient notice") do
  offenders(/\bNSAlert\s*\(/, allowed: ALERT_PRESENTERS)
end

# Logging: public interpolations may only carry counts, codes, phases and error types,
# never paths, file names, tags, titles, bookmarks or full error descriptions.
USER_DATA_IDENTIFIER = /\b(?:path|url|name|title|tags?|bookmark)(?![a-z])|(?:Path|URL|Url|Name|Title|Tags?|Bookmark|Description)(?![a-z])/

check("Logs never make paths, names, tags or error descriptions public") do
  swift_sources.flat_map do |path, code|
    code.scan(/\\\(((?:[^()]|\((?:[^()]|\([^()]*\))*\))*?),\s*privacy:\s*\.public\)/).flatten.filter_map do |expression|
      leaks_description = expression.match?(/String\(describing:/) && !expression.match?(/String\(describing:\s*type\(of:/)
      leaks_user_data = expression.match?(USER_DATA_IDENTIFIER)
      "#{path}: \\(#{expression}, privacy: .public)" if leaks_description || leaks_user_data
    end
  end
end

# MXF and other professional formats are read by extensions the user installs (Apple Pro Video Formats,
# Media Extensions such as QuickLook Video). Tagivy only opts in to them, once, before any media work.
check("Professional video extensions are registered at launch, only from FormatExtensions.swift") do
  delegate = read("App/AppDelegate.swift")
  will_finish = delegate[/func applicationWillFinishLaunching\(.*?\n    \}/m].to_s
  problems = []
  problems << "AppDelegate.applicationWillFinishLaunching does not register them" unless will_finish.include?("FormatExtensionSupport.registerProfessionalVideoExtensions()")
  problems + offenders(
    /\b(MTRegisterProfessionalVideoWorkflowFormatReaders|VTRegisterProfessionalVideoWorkflowVideoDecoders)\b/,
    allowed: ["Core/Media/FormatExtensions.swift"]
  )
end

# The only third-party dependency is Sparkle, pinned to an exact version and used by the updater alone.
SPARKLE_REPOSITORY = "https://github.com/sparkle-project/Sparkle"

check("Sparkle is the only Swift package, pinned exactly, and only the updater imports it") do
  project = read("VideoTagManager.xcodeproj/project.pbxproj")
  generator = read("tool/generate_xcode_project.rb")
  problems = []
  repositories = project.scan(/repositoryURL = "?([^";]+)"?;/).flatten.uniq
  problems << "Swift packages in pbxproj: #{repositories}" unless repositories == [SPARKLE_REPOSITORY]
  problems << "local Swift packages in pbxproj" if project.include?("XCLocalSwiftPackageReference")
  products = project.scan(/isa = XCSwiftPackageProductDependency;[^}]*?productName = "?([^";]+)"?;/m).flatten.uniq
  problems << "package products #{products}" unless products == ["Sparkle"]
  pinned = project[/requirement = \{[^}]*kind = exactVersion;[^}]*version = "?([^";]+)"?;/m, 1]
  problems << "Sparkle is not pinned to an exact version" unless pinned
  in_generator = generator[/"kind" => "exactVersion", "version" => "([^"]+)"/, 1]
  problems << "Sparkle version: project #{pinned}, generator #{in_generator}" unless pinned && pinned == in_generator
  problems << "Podfile or Cartfile present" if %w[Podfile Cartfile Package.swift].any? { |file| File.exist?(File.join(ROOT, file)) }
  problems + offenders(/^\s*import\s+Sparkle\b/, allowed: ["App/AppUpdateController.swift"])
end

check("Updates come from the appcast the release lane publishes, signed with the Sparkle key") do
  info = read("Config/Info.plist")
  fastfile = read("fastlane/Fastfile")
  value = ->(key) { info[%r{<key>#{key}</key>\s*<(?:string|integer)>([^<]*)</}, 1] }
  constant = ->(name) { fastfile[/^#{name} = "([^"]+)"/, 1] }
  expected_feed = "https://raw.githubusercontent.com/#{constant.call('DEFAULT_GITHUB_REPOSITORY')}/" \
                  "#{constant.call('APPCAST_BRANCH')}/#{constant.call('APPCAST_PATH')}"
  problems = []
  problems << "SUFeedURL #{value.call('SUFeedURL')}, release lane publishes #{expected_feed}" unless value.call("SUFeedURL") == expected_feed
  problems << "SUPublicEDKey is not a Sparkle EdDSA public key" unless value.call("SUPublicEDKey").to_s.match?(%r{\A[A-Za-z0-9+/]{43}=\z})
  %w[SUEnableInstallerLauncherService SUEnableDownloaderService SUVerifyUpdateBeforeExtraction SUEnableAutomaticChecks].each do |key|
    problems << "#{key} is not true" unless info.match?(%r{<key>#{key}</key>\s*<true/>})
  end
  # Sparkle's silent download reports no progress, so Tagivy downloads found updates through its user driver.
  problems << "SUAutomaticallyUpdate is set; background downloads go through the user driver" if info.include?("<key>SUAutomaticallyUpdate</key>")
  beta_number_key = read("App/AppConfiguration.swift")[/static let betaNumberInfoKey = "([^"]+)"/, 1]
  problems << "Info.plist #{beta_number_key} is not $(TAGIVY_BETA_NUMBER)" unless value.call(beta_number_key) == "$(TAGIVY_BETA_NUMBER)"
  problems << "release lane does not set TAGIVY_BETA_NUMBER to the beta number" unless fastfile.include?("TAGIVY_BETA_NUMBER=\#{beta}")
  problems << "release lane does not check the built app's #{beta_number_key}" unless fastfile.include?("Print :#{beta_number_key}")
  beta_in_app = read("App/AppUpdateController.swift")[/static let betaChannel = "([^"]+)"/, 1]
  beta_in_appcast = read("tool/appcast.rb")[/BETA_CHANNEL = "([^"]+)"/, 1]
  problems << "beta channel: app #{beta_in_app}, appcast #{beta_in_appcast}" unless beta_in_app && beta_in_app == beta_in_appcast
  problems
end

check("Build settings: macOS 14, Swift 6 complete concurrency, sandbox and hardened runtime") do
  project = read("VideoTagManager.xcodeproj/project.pbxproj")
  problems = []
  target_configurations = project.split("isa = XCBuildConfiguration;").drop(1)
                                 .map { |block| block[/buildSettings = \{.*?\n\t\t\t\};/m].to_s }
                                 .select { |settings| settings.include?("PRODUCT_BUNDLE_IDENTIFIER") }
  problems << "no target build configurations found" if target_configurations.empty?
  {
    "MACOSX_DEPLOYMENT_TARGET" => "14.0",
    "SWIFT_VERSION" => "6.0",
    "SWIFT_STRICT_CONCURRENCY" => "complete"
  }.each do |setting, expected|
    values = target_configurations.map { |settings| settings[/\b#{setting} = "?([^";]+)"?;/, 1] }.uniq
    problems << "#{setting} in target configurations: #{values}" unless values == [expected]
  end
  app_configurations = project.scan(/CODE_SIGN_ENTITLEMENTS = Config\/VideoTagManager\.entitlements;/).count
  %w[ENABLE_APP_SANDBOX ENABLE_HARDENED_RUNTIME].each do |setting|
    count = project.scan(/#{setting} = YES;/).count
    problems << "#{setting} = YES in #{count} of #{app_configurations} app configurations" unless count == app_configurations && count.positive?
  end
  problems
end

check("Project generator and Xcode project agree on version and build number") do
  project = read("VideoTagManager.xcodeproj/project.pbxproj")
  generator = read("tool/generate_xcode_project.rb")
  %w[MARKETING_VERSION CURRENT_PROJECT_VERSION].filter_map do |setting|
    in_project = project.scan(/#{setting} = "?([^";]+)"?;/).flatten.uniq
    in_generator = generator.scan(/settings\["#{setting}"\] = "([^"]+)"/).flatten.uniq
    "#{setting}: project #{in_project}, generator #{in_generator}" unless in_project.size == 1 && in_project == in_generator
  end
end

check("Lost access comes back only through automatic recovery of the recorded path or through Relink") do
  calls = offenders(/\brestoreOriginalPathAccess\(/, allowed: ["Core/Database/DatabaseStore.swift"])
  coordinator = read("Core/FileAccess/LibraryAccessCoordinator.swift")
  automatic = coordinator[/private func restoreAccessibleProtectedVideos\(\).*?\n    \}\n/m].to_s
  problems = []
  problems << "expected one call, from restoreAccessibleProtectedVideos: #{calls.join("; ")}" unless calls.size == 1 && automatic.include?("restoreOriginalPathAccess(")
  problems + offenders(/requires_recovery_verification = 1 WHERE video_id = \?"\)/)
end

check("CHANGELOG has an entry for the current version") do
  version = read("VideoTagManager.xcodeproj/project.pbxproj")[/MARKETING_VERSION = "?([^";]+)"?;/, 1]
  "no `## [#{version}]` or `## #{version}` heading" unless read("CHANGELOG.md").match?(/^##\s*\[?v?#{Regexp.escape(version.to_s)}\]?/)
end

# Localization: English is the development language; every string ships complete in en, zh-Hans, and ja
# with the same format placeholders, so no language ever shows a key or drops an argument.
check("Every localized string is translated in en, zh-Hans, and ja with matching placeholders") do
  catalog = JSON.parse(read("Resources/Localizable.xcstrings"))
  languages = %w[en zh-Hans ja]
  problems = []
  problems << "sourceLanguage is #{catalog["sourceLanguage"]}" unless catalog["sourceLanguage"] == "en"
  conversion = /%(?:(\d+)\$)?(?:#@(\w+)@|(?:ll|l)?[@dfuixX])/
  units_in = lambda do |node|
    units = node["stringUnit"] ? [node["stringUnit"]] : []
    (node["variations"] || {}).each_value { |cases| cases.each_value { |child| units.concat(units_in.call(child)) } }
    (node["substitutions"] || {}).each_value { |substitution| units.concat(units_in.call(substitution)) }
    units
  end
  arguments_in = lambda do |node|
    top = node["stringUnit"] ? [node["stringUnit"]] : []
    (node["variations"] || {}).each_value { |cases| cases.each_value { |child| top.concat(units_in.call(child)) } }
    top.map do |unit|
      position = 0
      unit["value"].to_s.scan(conversion).map do |explicit, substitution|
        position += 1
        explicit&.to_i || node.dig("substitutions", substitution.to_s, "argNum") || position
      end.sort.uniq
    end.uniq
  end
  catalog["strings"].each do |key, entry|
    localizations = entry["localizations"] || {}
    next if entry["shouldTranslate"] == false
    signatures = languages.map do |language|
      node = localizations[language] || {}
      units = units_in.call(node)
      if units.empty? || units.any? { |unit| unit["state"] != "translated" || unit["value"].to_s.empty? }
        problems << "#{key}: #{language} missing or untranslated"
      end
      arguments_in.call(node).flatten.sort.uniq
    end
    problems << "#{key}: arguments differ across #{languages.join(", ")}: #{signatures}" unless signatures.uniq.size == 1
    extra = localizations.keys - languages
    problems << "#{key}: unexpected languages #{extra}" unless extra.empty?
  end
  problems
end

require_relative "../tool/release_notes"

check("Beta release notes list only the changelog entries added since the previous beta") do
  previous = "### Added\n\n- Old feature.\n\n### Fixed\n\n- Old fix.\n"
  current = "### Added\n\n- Old feature.\n- New feature.\n\n### Fixed\n\n- Old fix.\n"
  changelog = "## [Unreleased]\n\n## [9.9.9] - 2026-01-01\n\n#{current}\n## [9.9.8]\n\n- Older.\n"
  problems = []
  problems << "section #{ReleaseNotes.section(changelog, '9.9.9').inspect}" unless ReleaseNotes.section(changelog, "9.9.9") == current.strip
  added = ReleaseNotes.added_since(previous, current)
  problems << "added_since #{added.inspect}" unless added == "### Added\n\n- New feature."
  problems << "unchanged section is not empty" unless ReleaseNotes.added_since(current, current).empty?
  problems
end

if $failures.empty?
  puts "\nAll project invariants hold."
else
  puts "\n#{$failures.size} invariant(s) failed."
  exit 1
end
