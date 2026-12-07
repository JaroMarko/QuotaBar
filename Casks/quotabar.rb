cask "quotabar" do
  version "1.7.3"
  sha256 "270ae9074df0a6a5ab2e729d3b02eac20b46f9701cea7f3cc0c248a611c553e8"

  url "https://github.com/JaroMarko/QuotaBar/releases/download/v#{version}/QuotaBar-#{version}-arm64.zip"
  name "QuotaBar"
  desc "Menu bar monitor for Claude, Codex and Gemini quotas"
  homepage "https://github.com/JaroMarko/QuotaBar"

  depends_on arch: :arm64
  depends_on macos: ">= :sonoma"

  app "QuotaBar.app"
end
