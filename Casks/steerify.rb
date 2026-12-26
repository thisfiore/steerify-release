cask "steerify" do
  version "0.5.40"
  sha256 "e3d61c47db17228292f77f4ad7290ce32e66ff3056bfb43b6194d77b0921ed2d"

  url "https://github.com/thisfiore/steerify-release/releases/download/v#{version}/Steerify-#{version}.dmg"
  name "Steerify"
  desc "Steering board for Claude Code sessions"
  homepage "https://steerify.dev/"

  depends_on macos: ">= :sequoia"

  app "Steerify.app"

  zap trash: "~/Library/Application Support/Steerify"
end
