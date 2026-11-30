class Fuji < Formula
  desc "Safe, open-source Fujifilm X-series camera CLI (USB C1-C7 slots, BLE backup, Wi-Fi import, in-camera RAW conversion)"
  homepage "https://github.com/maam00/fujikit"
  url "https://github.com/maam00/fujikit/archive/refs/tags/v0.1.0.tar.gz"
  sha256 "REPLACE_WITH_TAG_TARBALL_SHA256"
  license "MIT"
  head "https://github.com/maam00/fujikit.git", branch: "main"

  depends_on :macos
  depends_on xcode: ["16.0", :build]

  def install
    system "swift", "build",
           "--disable-sandbox",
           "-c", "release",
           "--product", "fuji",
           "-Xlinker", "-sectcreate",
           "-Xlinker", "__TEXT",
           "-Xlinker", "__info_plist",
           "-Xlinker", (buildpath/"Sources/fuji/Info.plist").to_s
    bin.install ".build/release/fuji"
  end

  test do
    assert_match "fuji", shell_output("#{bin}/fuji --help")
  end
end
