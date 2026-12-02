# ruby ios/fastlane/test/version_policy_test.rb (macOS: the IPA test needs zip, unzip and plutil).
require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../version_policy"

class VersionPolicyTest < Minitest::Test
  ROOT = File.expand_path("../../..", __dir__)
  FASTFILE = File.read(File.expand_path("../Fastfile", __dir__), encoding: "UTF-8")

  # --- The repository ---------------------------------------------------------

  def test_the_repo_version_matches_xcode
    version = read_version_file(ROOT)
    xcconfig = xcconfig_marketing_version(File.read(File.join(ROOT, "ios/Config/Shared.xcconfig"), encoding: "UTF-8"))
    problems = version_mismatches(version, xcconfig: xcconfig)
    assert_empty problems, problems.join("\n") + "\nRun: python3 scripts/version.py sync"
  end

  def test_the_fastfile_reads_version_and_hardcodes_none
    assert_match(/read_version_file/, FASTFILE)
    assert_match(/app_version:\s*release_version\b/, FASTFILE)
    assert_match(/Build\.all\(app_id: app\.id, version: release_version,/, FASTFILE)
    refute_match(/Build\.all\(app_id: app\.id, version: version,/, FASTFILE, "`version` is the App Store version object there")
    refute_match(/version:\s*"\d/, FASTFILE, "A version is written into the Fastfile; read VERSION instead")
    refute_match(/app_version:\s*"/, FASTFILE)
  end

  def test_the_fastfile_checks_versions_before_uploading_and_submitting
    assert_operator FASTFILE.index("prepare_release_version("), :<, FASTFILE.index("build_app(")
    assert_operator FASTFILE.index("require_ipa_version("), :<, FASTFILE.index("upload_to_testflight(")
    assert_operator FASTFILE.index("edit_version_problem(release_version"), :<, FASTFILE.index("submitted: true")
  end

  # --- Numbers ----------------------------------------------------------------

  def test_bumps
    assert_equal "1.1.1", bump_version("1.1.0", "patch")
    assert_equal "1.2.0", bump_version("1.1.7", "minor")
    assert_equal "2.0.0", bump_version("1.4.7", :major)
    assert_raises(RuntimeError) { bump_version("1.1.0", "build") }
    assert_raises(RuntimeError) { bump_version("1.0", "patch") }
  end

  def test_store_versions_may_have_two_parts
    assert_equal [1, 0, 0], store_version_parts("1.0")
    assert_equal [1, 1, 2], store_version_parts("1.1.2")
    assert_nil store_version_parts("one")
  end

  def test_markers
    assert_nil bump_marker("Shop list: counts (#412)")
    assert_equal "minor", bump_marker("Send List [minor]\n\nbody")
    assert_equal "major", bump_marker("Big change [MAJOR]")
    assert_equal "major", bump_marker("[minor] and [major]")
    assert_nil bump_marker(nil)
  end

  # --- Which version a release builds -------------------------------------------

  def test_nothing_on_the_store_keeps_version
    assert_equal "1.1.0", next_release_version("1.1.0", [], "")
  end

  def test_a_version_ahead_of_the_store_is_kept
    # 1.0 is live; 1.1.0 is new, so it's built as it is.
    assert_equal "1.1.0", next_release_version("1.1.0", ["1.0"], "")
  end

  def test_a_live_version_gets_a_patch
    assert_equal "1.1.1", next_release_version("1.1.0", ["1.0", "1.1.0"], "")
  end

  def test_a_marker_bumps_minor_or_major_instead
    assert_equal "1.2.0", next_release_version("1.1.0", ["1.1.0"], "Send List [minor]")
    assert_equal "2.0.0", next_release_version("1.1.0", ["1.1.0"], "[major]")
  end

  def test_a_marker_on_a_version_not_yet_live_counts_from_the_live_one
    # 1.0 live, VERSION already 1.1.0 by hand: [minor] asks for 1.1.0, which it is.
    assert_equal "1.1.0", next_release_version("1.1.0", ["1.0"], "[minor]")
    assert_equal "2.0.0", next_release_version("1.1.0", ["1.0"], "[major]")
  end

  def test_running_twice_changes_nothing_more
    first = next_release_version("1.1.0", ["1.1.0"], "[minor]")
    assert_equal first, next_release_version(first, ["1.1.0"], "[minor]")
  end

  def test_only_released_or_approved_states_close_a_version
    states = [["1.0", "READY_FOR_SALE"], ["1.1.0", "WAITING_FOR_REVIEW"], ["1.0.1", "PENDING_DEVELOPER_RELEASE"],
              ["1.2.0", "PREPARE_FOR_SUBMISSION"], ["1.1.0", "IN_REVIEW"]]
    assert_equal ["1.0", "1.0.1"], closed_store_versions(states)
  end

  # --- Mismatches ---------------------------------------------------------------

  def test_mismatches_name_each_place
    assert_empty version_mismatches("1.1.0", xcconfig: "1.1.0", ipa: "1.1.0", app_store: "1.1.0")
    problems = version_mismatches("1.1.0", xcconfig: "1.0", ipa: "1.1.0", app_store: "1.0")
    assert_equal 2, problems.size
    assert_includes problems[0], "VERSION says 1.1.0, but ios/Config/Shared.xcconfig's MARKETING_VERSION says 1.0."
    assert_includes problems[1], "App Store version"
    error = assert_raises(RuntimeError) { require_matching_versions("1.1.0", ipa: "1.0") }
    assert_includes error.message, "the built app's CFBundleShortVersionString says 1.0"
  end

  def test_the_editable_store_version
    assert_nil edit_version_problem("1.1.0", "1.1.0")
    assert_nil edit_version_problem("1.1.0", nil), "None yet: deliver creates it as VERSION"
    assert_includes edit_version_problem("1.1.0", "1.0"), "says 1.0"
  end

  def test_reads_the_ipa_version
    with_ipa("1.1.0") do |ipa|
      assert_equal "1.1.0", require_ipa_version(ipa, "1.1.0")
      error = assert_raises(RuntimeError) { require_ipa_version(ipa, "1.2.0") }
      assert_includes error.message, "VERSION says 1.2.0"
    end
  end

  # --- The release step, with fake App Store Connect and git --------------------------

  FakeStore = Struct.new(:versions_with_states)

  class FakeGit
    attr_reader :calls

    def initialize
      @calls = []
    end

    def commit(paths, message)
      @calls << [:commit, paths, message]
    end

    def tag(name)
      @calls << [:tag, name]
    end

    def push(tag)
      @calls << [:push, tag]
    end
  end

  def test_a_new_version_touches_nothing
    in_repo("1.1.0") do |root|
      git = FakeGit.new
      version = prepare_release_version(root: root, store: FakeStore.new([["1.0", "READY_FOR_SALE"]]), git: git,
                                        commit_message: "", push: true, log: ->(_) {})
      assert_equal "1.1.0", version
      assert_empty git.calls
      assert_equal ["1.1.0", "1.1.0"], files(root)
    end
  end

  def test_a_live_version_is_bumped_committed_tagged_and_pushed
    in_repo("1.1.0") do |root|
      git = FakeGit.new
      store = FakeStore.new([["1.0", "READY_FOR_SALE"], ["1.1.0", "PENDING_APPLE_RELEASE"]])
      version = prepare_release_version(root: root, store: store, git: git, commit_message: "Fix", push: true,
                                        log: ->(_) {})
      assert_equal "1.1.1", version
      assert_equal ["1.1.1", "1.1.1"], files(root)
      commit = git.calls[0]
      assert_equal :commit, commit[0]
      assert_equal VERSION_FILES, commit[1]
      assert_equal "Version 1.1.1", commit[2].lines.first.strip
      assert_includes commit[2], "[skip ci]"
      assert_equal [[:tag, "v1.1.1"], [:push, "v1.1.1"]], git.calls[1..]
    end
  end

  def test_a_marker_bumps_minor_and_local_runs_dont_push
    in_repo("1.1.0") do |root|
      git = FakeGit.new
      version = prepare_release_version(root: root, store: FakeStore.new([["1.1.0", "READY_FOR_SALE"]]), git: git,
                                        commit_message: "Send List [minor]", push: false, log: ->(_) {})
      assert_equal "1.2.0", version
      assert_equal [:commit, :tag], git.calls.map(&:first)
      assert_equal ["1.2.0", "1.2.0"], files(root)
    end
  end

  def test_a_bad_version_file_stops_the_release
    in_repo("1.1") do |root|
      assert_raises(RuntimeError) do
        prepare_release_version(root: root, store: FakeStore.new([]), git: FakeGit.new, commit_message: "",
                                push: false, log: ->(_) {})
      end
    end
  end

  private

  def in_repo(version)
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, "ios/Config"))
      File.write(File.join(root, "VERSION"), "#{version}\n")
      File.write(File.join(root, "ios/Config/Shared.xcconfig"),
                 "APP = DinnerOS\nMARKETING_VERSION = #{version}\nCURRENT_PROJECT_VERSION = 1\n")
      yield root
    end
  end

  def files(root)
    [File.read(File.join(root, "VERSION")).strip,
     xcconfig_marketing_version(File.read(File.join(root, "ios/Config/Shared.xcconfig"), encoding: "UTF-8"))]
  end

  def with_ipa(short_version)
    Dir.mktmpdir do |dir|
      app = File.join(dir, "Payload", "DinnerOS.app")
      FileUtils.mkdir_p(app)
      File.write(File.join(app, "Info.plist"), <<~PLIST)
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>#{short_version}</string></dict></plist>
      PLIST
      ipa = File.join(dir, "App.ipa")
      system("zip", "-qr", ipa, "Payload", chdir: dir) or raise "zip failed"
      yield ipa
    end
  end
end

# The TestFlight job may push the bump, and only with GITHUB_TOKEN, whose pushes start no new run.
class VersionBumpWorkflowTest < Minitest::Test
  WORKFLOW = File.read(File.expand_path("../../../.github/workflows/ios-ci.yml", __dir__), encoding: "UTF-8")

  def testflight_job
    WORKFLOW[/^  testflight:\n(.*?)(?=^  \S|\z)/m, 1]
  end

  def test_the_testflight_job_can_push
    assert_match(/permissions:\s*\n\s*contents: write/, testflight_job)
  end

  def test_the_push_uses_the_run_token_so_it_cannot_loop_ci
    assert_match(/actions\/checkout@v\d+\s*\n\s*with:\s*\n\s*token: \$\{\{ github\.token \}\}/, testflight_job)
    refute_match(/token: \$\{\{\s*secrets\./, testflight_job)
  end

  def test_the_bump_commit_says_skip_ci
    assert_includes File.read(File.expand_path("../version_policy.rb", __dir__), encoding: "UTF-8"), "[skip ci]"
  end
end
