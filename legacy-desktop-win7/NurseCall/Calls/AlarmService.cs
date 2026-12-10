using System;
using System.Collections.Generic;
using System.IO;
using System.Media;
using System.Threading.Tasks;
using NurseCall.Core;

namespace NurseCall.Calls
{
    /// <summary>
    /// Drives the chime and the window's always-on-top/focus behaviour.
    /// The ringing SET itself is decided by <see cref="AlarmLogic"/> (pure,
    /// tested); this class is the thin, untestable platform shell around it
    /// -- the WPF analogue of mobile-flutter/lib/desktop/desktop_alarm.dart.
    ///
    /// UI thread only. Windows plays one PlaySound per process, which is
    /// what both players below sit on: starting any sound silently replaces
    /// whichever one was playing. So "is the loop actually running" is
    /// tracked here (<see cref="_loopStarted"/>) rather than assumed from
    /// "there are calls ringing" -- the two used to be treated as the same
    /// thing, and a test chime pressed during an alarm left the ward silent
    /// for that call and every one after it.
    /// </summary>
    public class AlarmService
    {
        private readonly string _path;
        private readonly SoundPlayer _player;
        private HashSet<int> _ids = new HashSet<int>();
        private bool _loopStarted;
        private bool _loopFailureLogged;
        private int _testSequence;
        private bool _testing;

        public bool IsPlaying => _ids.Count > 0;

        /// <summary>
        /// Raised when ringing starts or stops, so the window can set
        /// Topmost and (via MainWindow's Deactivated handler) re-focus
        /// itself while a call is still waiting.
        /// </summary>
        public event Action<bool>? PlayingChanged;

        public AlarmService()
        {
            _path = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "Assets", "nursecall_chime.wav");
            _player = new SoundPlayer(_path);
            try
            {
                _player.LoadAsync();
            }
            catch
            {
                // A PC with no sound device at all must not crash startup --
                // the window still rings visually (always-on-top + focus).
            }
        }

        /// <summary>
        /// Rings for exactly <paramref name="ids"/>; an empty set stops it.
        /// Cheap to call on every feed update (it is called every second)
        /// -- the sound is only told when something has to change. That
        /// same once-a-second call is what retries a loop that failed to
        /// start, instead of giving up on it until the board next empties.
        /// </summary>
        public void Sync(HashSet<int> ids)
        {
            if (ids.Count == 0)
            {
                Stop();
                return;
            }
            var wasPlaying = IsPlaying;
            var changed = !SetsEqual(ids, _ids);
            if (changed) _ids = ids;
            // While a test chime is sounding the loop waits for it to end
            // (ResumeAfterTest) -- unless the ringing set just changed: a
            // new call outranks a sound test and takes the speaker at once.
            if (!_loopStarted && (!_testing || changed)) StartLoop();
            if (!wasPlaying) PlayingChanged?.Invoke(true);
        }

        private void StartLoop()
        {
            try
            {
                _player.PlayLooping();
                _loopStarted = true;
                _loopFailureLogged = false;
            }
            catch (Exception e)
            {
                _loopStarted = false;
                if (!_loopFailureLogged)
                {
                    _loopFailureLogged = true;
                    AppLog.Write("Signal ovozini ijro etib bo'lmadi: " + _path, e);
                }
            }
        }

        public void Stop()
        {
            if (_ids.Count == 0) return;
            _ids = new HashSet<int>();
            _loopStarted = false;
            try
            {
                _player.Stop();
            }
            catch
            {
            }
            PlayingChanged?.Invoke(false);
        }

        /// <summary>
        /// Plays the chime once, for a settings "test the sound" row. The
        /// one-shot takes the speaker away from a looping alarm (see the
        /// class comment), so when it ends the loop is started again if
        /// anything is still ringing.
        /// </summary>
        public void Test()
        {
            var sequence = ++_testSequence;
            _testing = true;
            _loopStarted = false;
            try
            {
                var ui = TaskScheduler.FromCurrentSynchronizationContext();
                var path = _path;
                Task.Run(() =>
                {
                    try
                    {
                        // Its own player: PlaySync blocks this pool thread
                        // for the length of the chime, and the shared one
                        // belongs to the UI thread.
                        using (var once = new SoundPlayer(path)) once.PlaySync();
                    }
                    catch
                    {
                    }
                }).ContinueWith(_ => ResumeAfterTest(sequence), ui);
            }
            catch
            {
                ResumeAfterTest(sequence);
            }
        }

        private void ResumeAfterTest(int sequence)
        {
            if (sequence != _testSequence) return; // a newer test chime is still sounding
            _testing = false;
            // Regardless of _loopStarted: a Sync can start the loop in the
            // moment between Test() and the pool thread reaching PlaySound,
            // and the chime then replaces that loop while the flag still
            // says it is running. Restarting a loop that did survive costs
            // one audible restart; trusting the flag costs a silent alarm.
            if (_ids.Count > 0) StartLoop();
        }

        private static bool SetsEqual(HashSet<int> a, HashSet<int> b) => a.SetEquals(b);
    }
}
