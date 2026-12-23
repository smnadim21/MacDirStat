class MacdirstatCli < Formula
  desc "Disk usage treemap for the terminal, with a native Mac app"
  homepage "https://github.com/smnadim21/MacDirStat"
  url "https://github.com/smnadim21/MacDirStat/archive/refs/tags/v1.1.0.tar.gz"
  sha256 "038b0509f979909f7d4ecdde899070dc206bfa92be789ec1eb5773c5881e685b"
  license "MIT"

  depends_on macos: :ventura

  def install
    ENV["ARCHS"] = Hardware::CPU.arch.to_s
    system "./build.sh"
    prefix.install "build/MacDirStat.app"
    bin.install_symlink prefix/"MacDirStat.app/Contents/MacOS/MacDirStat" => "macdirstat"
  end

  def caveats
    <<~EOS
      Open the app window on any folder with:
        macdirstat open ~/Downloads
      To list the app in ~/Applications:
        mkdir -p ~/Applications && ln -sf #{opt_prefix}/MacDirStat.app ~/Applications/
    EOS
  end

  test do
    (testpath/"data/movie.mp4").write "x" * 100_000
    assert_match "movie.mp4", shell_output("#{bin}/macdirstat files #{testpath}/data --json")
    assert_match version.to_s, shell_output("#{bin}/macdirstat --version")
  end
end
