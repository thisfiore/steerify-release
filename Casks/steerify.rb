cask "steerify" do
  version "0.5.32"
  sha256 "5bc060a643c0631e82b4f315d77ae2988bfdef0b343acd32f96743876260bd4d"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
