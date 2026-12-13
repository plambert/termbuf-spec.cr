require "./spec_helper"

# The install snippet in the README names a version range, and a release that
# bumps the minor version leaves it pointing at the old one unless something
# checks.
Spectator.describe "the README" do
  it "installs the current minor version" do
    readme = File.read File.join(__DIR__, "..", "README.md")
    pinned = readme.match!(/termbuf-spec:\n\s+github: plambert\/termbuf-spec\.cr\n\s+version: "~> (\d+\.\d+)"/)[1]

    expect(pinned).to eq TermBuf::Spec::VERSION.split('.')[0, 2].join('.')
  end
end
