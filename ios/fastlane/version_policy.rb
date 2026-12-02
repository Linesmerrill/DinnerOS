# The app's version (Merrill, Nov 30 2026). VERSION at the repo root is the source of truth;
# scripts/version.py writes it into ios/Config/Shared.xcconfig's MARKETING_VERSION. The build
# number is separate and stays automatic (TestFlight's latest + 1).
#
# Bumps: patch happens on its own here when App Store Connect already has VERSION live or
# waiting to go live. Minor and major happen only through `make version-bump PART=...` or a
# [minor] / [major] marker in the merge commit message.
require "open3"

VERSION_REPO_ROOT = File.expand_path("../..", __dir__)
VERSION_FILES = ["VERSION", "ios/Config/Shared.xcconfig"].freeze

# App Store states in which a version's number is used up: Apple has approved it, so it is
# live or about to be, and won't take another build of it.
CLOSED_VERSION_STATES = %w[
  READY_FOR_SALE READY_FOR_DISTRIBUTION ACCEPTED PENDING_DEVELOPER_RELEASE PENDING_APPLE_RELEASE
  PROCESSING_FOR_APP_STORE PROCESSING_FOR_DISTRIBUTION REPLACED_WITH_NEW_VERSION
  DEVELOPER_REMOVED_FROM_SALE REMOVED_FROM_SALE
].freeze

SEMVER_PATTERN = /\A(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)\z/

# "1.1.0" -> [1, 1, 0]. Raises for anything that isn't three numbers.
def semver_parts(text)
  match = SEMVER_PATTERN.match(text.to_s.strip)
  raise "VERSION must look like 1.2.3, not #{text.to_s.strip.inspect}" unless match
  match.captures.map(&:to_i)
end

# An App Store Connect version string, which may have two parts ("1.0" is 1.0.0). nil if it
# isn't a version.
def store_version_parts(text)
  match = /\A(\d+)(?:\.(\d+))?(?:\.(\d+))?\z/.match(text.to_s.strip)
  match && match.captures.map(&:to_i)
end

def bump_version(version, part)
  major, minor, patch = semver_parts(version)
  case part.to_s
  when "major" then "#{major + 1}.0.0"
  when "minor" then "#{major}.#{minor + 1}.0"
  when "patch" then "#{major}.#{minor}.#{patch + 1}"
  else raise "Bump patch, minor or major, not #{part.inspect}"
  end
end

# The bump a merge commit asks for: "major" for [major], "minor" for [minor], else nil.
def bump_marker(commit_message)
  text = commit_message.to_s
  return "major" if text.match?(/\[major\]/i)
  return "minor" if text.match?(/\[minor\]/i)
  nil
end

# The version this release must use. Nothing closed yet: VERSION as it is. Otherwise at least
# one step past the newest closed version (patch, or what the commit's marker asks for), and
# never lower than VERSION, so a bump made by hand stands and a second run changes nothing.
def next_release_version(current, closed_versions, commit_message)
  semver_parts(current)
  newest = closed_versions.map { |v| store_version_parts(v) }.compact.max
  return current if newest.nil?

  target = bump_version(newest.join("."), bump_marker(commit_message) || "patch")
  (semver_parts(target) <=> semver_parts(current)).positive? ? target : current
end

# The version strings App Store Connect has closed, from [version_string, state] pairs.
def closed_store_versions(versions_with_states)
  versions_with_states.select { |_, state| CLOSED_VERSION_STATES.include?(state.to_s) }.map(&:first)
end

def read_version_file(root = VERSION_REPO_ROOT)
  path = File.join(root, "VERSION")
  raise "No VERSION file at #{path}" unless File.file?(path)
  text = File.read(path, encoding: "UTF-8").strip
  semver_parts(text)
  text
end

def xcconfig_marketing_version(text)
  text[/^\s*MARKETING_VERSION\s*=\s*(\S*)/, 1]
end

# Writes version into VERSION and the xcconfig, as scripts/version.py does.
def write_version_files(root, version)
  semver_parts(version)
  File.write(File.join(root, "VERSION"), "#{version}\n")
  path = File.join(root, VERSION_FILES[1])
  text = File.read(path, encoding: "UTF-8")
  raise "#{VERSION_FILES[1]} has no MARKETING_VERSION line" unless xcconfig_marketing_version(text)
  File.write(path, text.sub(/^(\s*MARKETING_VERSION\s*=\s*)\S*/) { "#{Regexp.last_match(1)}#{version}" })
end

# Plain sentences naming each place that disagrees with VERSION; empty when all agree. A nil
# place wasn't checked.
def version_mismatches(version, xcconfig: nil, ipa: nil, app_store: nil)
  problems = []
  checks = [
    [xcconfig, "ios/Config/Shared.xcconfig's MARKETING_VERSION"],
    [ipa, "the built app's CFBundleShortVersionString"],
    [app_store, "the App Store version being prepared in App Store Connect"]
  ]
  checks.each do |value, place|
    next if value.nil?
    problems << "VERSION says #{version}, but #{place} says #{value.to_s.empty? ? 'nothing' : value}." if value.to_s != version
  end
  problems
end

def require_matching_versions(version, **places)
  problems = version_mismatches(version, **places)
  return if problems.empty?
  advice = "Run `python3 scripts/version.py sync`, or `make version-bump PART=...`, so they agree."
  raise RuntimeError, (problems + [advice]).join("\n")
end

# What App Store Connect's editable version means for VERSION: nil when it matches, or when
# there is none (deliver creates it as VERSION); otherwise a sentence naming both.
def edit_version_problem(version, edit_version_string)
  return nil if edit_version_string.nil? || edit_version_string == version
  version_mismatches(version, app_store: edit_version_string).first
end

# One value from the app's Info.plist inside an IPA (Payload/<App>.app/Info.plist), the same
# way sdk_check.rb reads DTSDKName.
def ipa_info_value(ipa_path, key)
  list, status = Open3.capture2("unzip", "-Z1", ipa_path)
  raise "Couldn't read #{ipa_path}" unless status.success?
  plist = list.lines.map(&:strip).find { |line| line.match?(%r{\APayload/[^/]+\.app/Info\.plist\z}) }
  raise "No app Info.plist in #{ipa_path}" unless plist
  xml, status = Open3.capture2("unzip", "-p", ipa_path, plist)
  raise "Couldn't unzip #{plist}" unless status.success?
  value, _, status = Open3.capture3("plutil", "-extract", key, "raw", "-o", "-", "-", stdin_data: xml)
  raise "The app's Info.plist has no #{key}" unless status.success?
  value.strip
end

def require_ipa_version(ipa_path, version)
  built = ipa_info_value(ipa_path, "CFBundleShortVersionString")
  require_matching_versions(version, ipa: built)
  puts "Version check: the app is #{built}"
  built
end

# Before a release: if App Store Connect already has VERSION live or waiting to go live, moves
# VERSION on (patch, or the commit's [minor]/[major]), commits "Version X.Y.Z" and tags vX.Y.Z.
# Returns the version to build. `store` answers #versions_with_states; `git` answers #commit,
# #tag and #push. Both are fakes in the tests (test/version_policy_test.rb).
def prepare_release_version(root:, store:, git:, commit_message:, push:, log: method(:puts))
  current = read_version_file(root)
  closed = closed_store_versions(store.versions_with_states)
  version = next_release_version(current, closed, commit_message)
  if version == current
    log.call("Version #{current} isn't on the App Store yet; building it.")
    return current
  end

  write_version_files(root, version)
  # [skip ci]: the push needs no second run; this one builds the new version already.
  git.commit(VERSION_FILES, "Version #{version}\n\n#{current} is already on the App Store. [skip ci]")
  git.tag("v#{version}")
  git.push("v#{version}") if push
  log.call("Version #{current} is already on the App Store, so this release is #{version}.")
  version
end

# The real App Store Connect, through the Spaceship session fastlane's api key opened.
class AppStoreVersionList
  def initialize(app)
    @app = app
  end

  def versions_with_states
    @app.get_app_store_versions(filter: { platform: "IOS" }).map do |v|
      state = (v.respond_to?(:app_version_state) && v.app_version_state) || v.app_store_state
      [v.version_string, state]
    end
  end
end

# The real git, in the repository root.
class VersionGit
  def initialize(root)
    @root = root
  end

  def commit(paths, message)
    run("add", "--", *paths)
    run("-c", "user.name=DinnerOS Release", "-c", "user.email=release@dinneros.app", "commit", "-m", message)
  end

  def tag(name)
    run("tag", "-a", name, "-m", name)
  end

  # The commit to the branch the run checked out, then its tag. A refused push (main moved on)
  # stops the release before anything is built.
  def push(tag)
    branch = run("rev-parse", "--abbrev-ref", "HEAD").strip
    branch = ENV.fetch("GITHUB_REF_NAME", "main") if branch == "HEAD"
    run("push", "origin", "HEAD:refs/heads/#{branch}")
    run("push", "origin", "refs/tags/#{tag}")
  end

  private

  def run(*args)
    out, err, status = Open3.capture3("git", "-C", @root, *args)
    raise "git #{args.join(' ')} failed: #{err.strip}" unless status.success?
    out
  end
end
