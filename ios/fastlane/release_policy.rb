# Every App Store version releases itself as soon as Apple approves it (Merrill, Nov 30 2026).
# Submitting for review still needs Merrill's OK; only the release step is automatic.
RELEASE_TYPE = "AFTER_APPROVAL"

# Stops a submission whose version in App Store Connect would wait for a manual release.
def require_auto_release(release_type, version_string)
  return if release_type == RELEASE_TYPE
  raise "Version #{version_string} is set to #{release_type.inspect} in App Store Connect, " \
        "not #{RELEASE_TYPE}: it would wait for a manual release. Nothing was submitted."
end

# Lines of a Fastfile that would put a version up as a manual or scheduled release.
def manual_release_lines(fastfile_text)
  fastfile_text.lines.each_with_index.map do |line, i|
    code = line.sub(/#.*/, "")
    "line #{i + 1}: #{line.strip}" if code.match?(/automatic_release:\s*false|releaseType:\s*"(MANUAL|SCHEDULED)"/)
  end.compact
end
