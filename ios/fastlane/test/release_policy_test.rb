# ruby ios/fastlane/test/release_policy_test.rb
require "minitest/autorun"
require_relative "../release_policy"

class ReleasePolicyTest < Minitest::Test
  FASTFILE = File.read(File.expand_path("../Fastfile", __dir__), encoding: "UTF-8")

  def test_the_policy_is_release_after_approval
    assert_equal "AFTER_APPROVAL", RELEASE_TYPE
  end

  def test_an_auto_release_version_passes
    assert_nil require_auto_release("AFTER_APPROVAL", "1.1.0")
  end

  def test_a_manual_or_scheduled_version_is_refused
    %w[MANUAL SCHEDULED].each do |type|
      error = assert_raises(RuntimeError) { require_auto_release(type, "1.1.0") }
      assert_includes error.message, "1.1.0"
      assert_includes error.message, "manual release"
    end
    assert_raises(RuntimeError) { require_auto_release(nil, "1.1.0") }
  end

  def test_the_fastfile_never_asks_for_a_manual_release
    assert_empty manual_release_lines(FASTFILE)
  end

  def test_the_fastfile_releases_automatically_and_checks_before_submitting
    assert_match(/automatic_release:\s*true/, FASTFILE)
    assert_match(/releaseType:\s*RELEASE_TYPE/, FASTFILE)
    assert_match(/require_auto_release\(release_type/, FASTFILE)
    assert_operator FASTFILE.index("require_auto_release(release_type"), :<, FASTFILE.index("submitted: true")
  end

  def test_manual_lines_are_found
    text = %(deliver(\n  automatic_release: false,\n)\nx = { releaseType: "MANUAL" }\n# automatic_release: false\n)
    assert_equal ["line 2: automatic_release: false,", 'line 4: x = { releaseType: "MANUAL" }'], manual_release_lines(text)
  end
end
