cask "quotabar" do
  version "1.8.0"
  sha256 "53f57a66af418faca69f4ccd990785fcee44fb8fc3ef0eb369d5a828d11bbfe6"

  url "https://github.com/JaroMarko/QuotaBar/releases/download/v#{version}/QuotaBar-#{version}-arm64.zip"
  name "QuotaBar"
  desc "Menu bar monitor for Claude, Codex and Gemini quotas"
  homepage "https://github.com/JaroMarko/QuotaBar"

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "QuotaBar.app"
end
