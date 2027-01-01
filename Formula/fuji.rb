class Fuji < Formula
  desc "Safe, open-source Fujifilm X-series camera CLI and native MCP server"
  homepage "https://github.com/maam00/fujikit"
  version "0.10.0"
  license "MIT"

  on_macos do
    on_arm do
      url "https://github.com/maam00/fujikit/releases/download/v0.10.0/fuji-v0.10.0-macos-arm64.tar.gz"
      sha256 "88ec170184ecb669e94d347fd4894128f0d363c1a62646070f23d636acf05cdc"
    end
  end

  head do
    url "https://github.com/maam00/fujikit.git", branch: "main"
    depends_on xcode: ["16.0", :build]
  end

  depends_on macos: :sequoia

  def install
    if build.head?
      system "swift", "build",
             "--disable-sandbox",
             "-c", "release",
             "--product", "fuji",
             "-Xlinker", "-sectcreate",
             "-Xlinker", "__TEXT",
             "-Xlinker", "__info_plist",
             "-Xlinker", (buildpath/"Sources/fuji/Info.plist").to_s
      bin.install ".build/release/fuji"
    else
      bin.install "fuji"
    end
  end

  test do
    assert_match "fuji <command>", shell_output("#{bin}/fuji --help")
    mcp_init = '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}'
    assert_match '"name":"fujikit"', pipe_output("#{bin}/fuji mcp", "#{mcp_init}\n")
  end
end
