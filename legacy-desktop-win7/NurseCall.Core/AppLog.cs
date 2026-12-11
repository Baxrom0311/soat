using System;
using System.IO;

namespace NurseCall.Core
{
    /// <summary>
    /// A plain text log next to the saved session
    /// (%LOCALAPPDATA%\NurseCall\nursecall.log). This process is the ward's
    /// alarm and nobody is watching a console on a ward PC, so the few
    /// things that go wrong silently -- an exception the global handlers
    /// swallowed to keep the alarm alive, a chime that would not play, a
    /// WebSocket this Windows cannot open -- are written here for whoever
    /// is sent to look afterwards.
    ///
    /// Never throws: a log that cannot be written must not become the
    /// reason an alert is missed.
    /// </summary>
    public static class AppLog
    {
        /// <summary>Past this the file is started again rather than left to grow for months.</summary>
        private const long MaxBytes = 1024 * 1024;

        private static readonly object Gate = new object();
        private static string? _path;

        public static void Write(string message, Exception? error = null)
        {
            try
            {
                lock (Gate)
                {
                    var path = _path ??= ResolvePath();
                    var info = new FileInfo(path);
                    if (info.Exists && info.Length > MaxBytes) info.Delete();
                    var line = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + message;
                    if (error != null) line += Environment.NewLine + error;
                    File.AppendAllText(path, line + Environment.NewLine);
                }
            }
            catch
            {
            }
        }

        private static string ResolvePath()
        {
            var dir = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "NurseCall");
            Directory.CreateDirectory(dir);
            return Path.Combine(dir, "nursecall.log");
        }
    }
}
