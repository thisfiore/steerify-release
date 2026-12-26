cask "steerify" do
  version "0.5.39"
  sha256 "e3423bc6c71d9425e16d963c6ff4c2477ce46bf6daf7c8019b7cd44632e0cf77"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
