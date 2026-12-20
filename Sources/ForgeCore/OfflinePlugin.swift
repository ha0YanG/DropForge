import Foundation

/// Only the host supplies the profile. Paths are sandbox parameters, never source text.
public enum OfflinePlugin {
    public static let launcher = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    private static let profile = #"""
(version 1)
(deny default)
(import "dyld-support.sb")
(deny network*)
(allow process-exec process-fork sysctl-read file-read-metadata)
(allow file-read* file-map-executable
  (subpath "/usr/bin") (subpath "/usr/lib") (subpath "/usr/share")
  (subpath "/System/Library") (subpath "/bin")
  (subpath "/Library/Developer/CommandLineTools") (subpath "/Applications/Xcode.app")
  (subpath "/private/var/db/timezone")
  (literal "/dev/random" "/dev/urandom" "/dev/zero" "/private/etc/localtime")
  (subpath (param "PLUGIN")))
(allow file-read* file-write* (subpath (param "OUT")) (literal "/dev/null"))
(allow mach-lookup (global-name "com.apple.audio.AudioComponentRegistrar")
                   (global-name "com.apple.audio.ComponentRegistrar")
                   (global-name "com.apple.audio.AudioCodecRegistrar"))
"""#

    public static func arguments(for job: Request, bundle: URL, entry: URL) throws -> [String] {
        guard FileManager.default.isExecutableFile(atPath: launcher.path) else {
            throw OperationError.message("无法启用离线沙盒，已阻止运行外部插件。")
        }
        func path(_ url: URL) -> String { url.resolvingSymlinksInPath().path }
        var args = ["-D", "PLUGIN="+path(bundle), "-D", "OUT="+path(URL(fileURLWithPath: job.outputDir))]
        var rules = profile
        let incoming = bundle.deletingLastPathComponent().appendingPathComponent("incoming")
        args += ["-D", "INCOMING="+path(incoming)]
        rules += "\n(allow file-read* (subpath (param \"INCOMING\")))"
        for (index, input) in job.inputs.enumerated() {
            let name = "INPUT"+String(index)
            let url = URL(fileURLWithPath: input)
            guard try url.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal == true,
                  try FileManager.default.attributesOfItem(atPath:input)[.type] as? FileAttributeType == .typeRegular else {
                throw OperationError.message("外部插件只接受本地普通文件。")
            }
            args += ["-D", name+"="+path(url)]
            rules += "\n(allow file-read* (literal (param \""+name+"\")))"
        }
        return args + ["-p", rules, entry.path]
    }
}
