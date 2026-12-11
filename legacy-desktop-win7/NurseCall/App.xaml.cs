using System;
using System.Net;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Threading;
using NurseCall.Auth;
using NurseCall.Calls;
using NurseCall.Core;

namespace NurseCall
{
    /// <summary>
    /// Owns the process: one instance, one session, one window at a time.
    ///
    /// ShutdownMode is OnExplicitShutdown (App.xaml). With WPF's default
    /// (OnLastWindowClose) the login dialog closing -- the only window open
    /// at that moment -- counts as the last window closing, and the app shut
    /// itself down the instant somebody signed in. So nothing ends this
    /// process implicitly any more: every way out goes through
    /// <see cref="AfterMainClosed"/> or an explicit Shutdown() below.
    /// </summary>
    public partial class App : Application
    {
        /// <summary>
        /// "Local\": one per Windows logon session, which is also the scope
        /// of the saved session file. Two copies on one desktop would be
        /// two alarms looping over each other and two always-on-top
        /// windows taking focus from one another.
        /// </summary>
        private const string InstanceMutexName = "Local\\NurseCall.Legacy.SingleInstance";

        /// <summary>
        /// The phone app renews its 90-day token every time it comes to the
        /// foreground (mobile-flutter/lib/auth/session_store.dart's renew).
        /// A ward PC is never "brought to the foreground" -- it is started
        /// once and left running for months -- so the same renewal runs at
        /// startup and then on a clock.
        /// </summary>
        private static readonly TimeSpan RenewEvery = TimeSpan.FromHours(12);

        private Mutex? _instanceMutex;
        private bool _ownsInstanceMutex;
        private ApiClient _api = null!;
        private SessionStore _sessions = null!;
        private CallsFeed _feed = null!;
        private AlarmService _alarm = null!;
        private MainWindow? _main;
        private DispatcherTimer? _renewTimer;
        private bool _renewing;

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);
            InstallCrashHandlers();
            try
            {
                Start();
            }
            catch (Exception error)
            {
                // Nothing is on screen yet, so there is nothing to keep
                // alive: say why and leave, rather than linger as an
                // invisible process that holds the single-instance mutex.
                AppLog.Write("Dasturni ishga tushirib bo'lmadi.", error);
                MessageBox.Show("NurseCall ishga tushmadi:\n" + error.Message, "NurseCall",
                    MessageBoxButton.OK, MessageBoxImage.Error);
                Shutdown(1);
            }
        }

        private void Start()
        {
            // Windows 7's .NET Framework does not negotiate TLS 1.2 on its
            // own -- ServicePointManager defaults to whatever the OS's old
            // SChannel policy allows, which on Windows 7 can exclude 1.2
            // entirely. nurcecall.boos.uz (like any current server) refuses
            // anything older, so without this line every HTTPS call AND the
            // wss:// socket both fail silently/hang -- which reads exactly
            // like "can't load data from the server," on both the REST poll
            // and the WS accelerator at once, since both are TLS underneath.
            // Must run before the first HttpClient/ClientWebSocket is built.
            ServicePointManager.SecurityProtocol = SecurityProtocolType.Tls12;

            if (!ClaimSingleInstance())
            {
                MessageBox.Show("NurseCall allaqachon ishlayapti — vazifalar panelidagi oynani oching.", "NurseCall",
                    MessageBoxButton.OK, MessageBoxImage.Information);
                Shutdown();
                return;
            }

            _api = new ApiClient();
            _sessions = new SessionStore(_api);
            _sessions.Restore();
            _alarm = new AlarmService();
            _feed = new CallsFeed(_api, onUnauthorized: OnUnauthorized);

            if (!_sessions.IsSignedIn && !ShowLogin())
            {
                Shutdown();
                return;
            }

            OpenMain();

            _renewTimer = new DispatcherTimer { Interval = RenewEvery };
            _renewTimer.Tick += (s, e) => { _ = RenewSessionAsync(); };
            _renewTimer.Start();
            _ = RenewSessionAsync();
        }

        protected override void OnExit(ExitEventArgs e)
        {
            try
            {
                _renewTimer?.Stop();
                _feed?.Stop();
                if (_ownsInstanceMutex) _instanceMutex?.ReleaseMutex();
                _instanceMutex?.Dispose();
            }
            catch
            {
            }
            base.OnExit(e);
        }

        /// <summary>False when another NurseCall already runs in this Windows session.</summary>
        private bool ClaimSingleInstance()
        {
            try
            {
                _instanceMutex = new Mutex(true, InstanceMutexName, out var createdNew);
                _ownsInstanceMutex = createdNew;
                return createdNew;
            }
            catch (Exception error)
            {
                // The guard is a convenience; failing to create it must not
                // be the reason a ward has no alarm.
                AppLog.Write("Yagona nusxa qulfini yaratib bo'lmadi.", error);
                return true;
            }
        }

        /// <summary>
        /// The last line of defence. This process is the ward's alarm: an
        /// exception in some button handler is a bug to log, not a reason
        /// for the PC to stop ringing until somebody notices the window is
        /// gone.
        /// </summary>
        private void InstallCrashHandlers()
        {
            DispatcherUnhandledException += (s, e) =>
            {
                AppLog.Write("Kutilmagan xato (UI).", e.Exception);
                e.Handled = true;
                // Kept alive only while there is a window to keep alive --
                // one somebody can actually see. A window is listed in
                // Windows from its constructor on, so a bare count would
                // also count one whose constructor is what just threw.
                if (!HasUsableWindow()) Shutdown(1);
            };
            // Cannot be "handled" -- the runtime is already going down by
            // the time this fires -- but the reason is at least written.
            AppDomain.CurrentDomain.UnhandledException += (s, e) =>
                AppLog.Write("Kutilmagan xato (dastur to'xtadi).", e.ExceptionObject as Exception);
            TaskScheduler.UnobservedTaskException += (s, e) =>
            {
                AppLog.Write("Kutilmagan xato (fon vazifasi).", e.Exception);
                e.SetObserved();
            };
        }

        private bool HasUsableWindow()
        {
            foreach (Window window in Windows)
            {
                if (window.IsLoaded && window.IsVisible) return true;
            }
            return false;
        }

        /// <summary>
        /// Topmost, and shown only when no main window exists: a login
        /// dialog that opens underneath something else is a PC that looks
        /// frozen while it waits for a password nobody can see a box for.
        /// </summary>
        private bool ShowLogin()
        {
            var login = new LoginWindow(_api, _sessions) { Topmost = true };
            return login.ShowDialog() == true;
        }

        private void OpenMain()
        {
            var main = new MainWindow(_api, _sessions, _feed, _alarm);
            main.Closed += OnMainClosed;
            _main = main;
            MainWindow = main;
            main.Show();
        }

        private void OnMainClosed(object? sender, EventArgs e)
        {
            if (!ReferenceEquals(sender, _main)) return;
            _main = null;
            // Deferred: the window is still in the middle of being
            // destroyed here, which is no place to open a modal dialog.
            Dispatcher.BeginInvoke(new Action(AfterMainClosed));
        }

        /// <summary>
        /// The one place that decides what a closed main window means.
        /// Still signed in: the nurse confirmed she wants the program shut.
        /// Signed out (the "Chiqish" button, or the server rejecting the
        /// session): back to the login window, and a new board for whoever
        /// signs in next -- signing out used to end the process, leaving
        /// the next shift to find and start the program again.
        /// </summary>
        private void AfterMainClosed()
        {
            if (_main != null) return;
            try
            {
                if (_sessions.IsSignedIn)
                {
                    Shutdown();
                    return;
                }
                if (ShowLogin()) OpenMain();
                else Shutdown();
            }
            catch (Exception error)
            {
                // Same reasoning as OnStartup: no board could be put on
                // screen, so leave loudly rather than stay behind as a
                // windowless, silent process that also holds the
                // single-instance mutex and so blocks the next start.
                AppLog.Write("Oynani ochib bo'lmadi -- dastur yopilmoqda.", error);
                Shutdown(1);
            }
        }

        /// <summary>
        /// The session was rejected server-side (deleted, password changed
        /// elsewhere). Back to the login window rather than a board that
        /// has quietly stopped updating -- a stale board is worse than an
        /// empty one, it looks like a quiet ward. Called from whichever
        /// thread the 401 landed on.
        /// </summary>
        private void OnUnauthorized()
        {
            try
            {
                Dispatcher.BeginInvoke(new Action(HandleUnauthorized));
            }
            catch
            {
                // The dispatcher is already shutting down; nothing to show.
            }
        }

        private void HandleUnauthorized()
        {
            if (!_sessions.IsSignedIn) return; // already on its way to the login window
            AppLog.Write("Sessiya server tomonidan rad etildi (401) -- qayta kirish so'raladi.");
            // In this order: the feed has stopped ticking, so nothing else
            // would ever stop an alarm that was ringing when the 401 came.
            _alarm.Stop();
            _feed.Reset();
            _sessions.SignOut();
            try
            {
                // The old board goes BEFORE the login dialog opens, and
                // AfterMainClosed opens it. Leaving it up meant two boards
                // after signing back in, and a login box hidden under one.
                _main?.Close();
            }
            catch (InvalidOperationException)
            {
                // Already closing (its own "close the program?" prompt is
                // up). MainWindow.OnClosing lets a signed-out window go
                // whatever is answered there.
            }
        }

        private async Task RenewSessionAsync()
        {
            if (_renewing) return;
            _renewing = true;
            try
            {
                if (await _sessions.RenewAsync())
                {
                    var token = _sessions.Session?.AccessToken;
                    if (token != null) _feed.UpdateToken(token);
                }
            }
            catch (Exception error)
            {
                AppLog.Write("Sessiyani yangilab bo'lmadi.", error);
            }
            finally
            {
                _renewing = false;
            }
        }
    }
}
