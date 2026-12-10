using System;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;

namespace NurseCall.Core
{
    public enum LiveEvent
    {
        NewCall,
        Acknowledged,
        Other
    }

    /// <summary>
    /// The live WS accelerator -- ported from mobile-flutter/lib/api/live_socket.dart.
    /// The REST poll in <see cref="CallsFeed"/> is the safety net; this is
    /// what makes a new call appear immediately instead of on the next poll.
    /// Authenticates the way server/app/routers/ws.py expects: the bearer
    /// token goes in the WebSocket subprotocol list
    /// (<c>Sec-WebSocket-Protocol: bearer, &lt;token&gt;</c>), never a query
    /// string -- a query string lands verbatim in nginx's access log.
    ///
    /// On Windows 7 this never connects, and that is expected: .NET
    /// Framework's <see cref="ClientWebSocket"/> is a wrapper over an OS
    /// component that only exists from Windows 8 / Server 2012 on, and
    /// throws <see cref="PlatformNotSupportedException"/> anywhere older.
    /// That is detected once, logged, and never retried
    /// (<see cref="Unsupported"/>); on Windows 7 the feed's 5-second REST
    /// poll IS the delivery mechanism, not a fallback. The socket only
    /// earns its keep when this same client is installed on Windows 8+.
    ///
    /// This class never decides a session is dead. Whatever close code the
    /// server sends -- 4401 for a rejected token, 4503 when it could not
    /// verify the session because of a fault of its own -- the answer here
    /// is the same: reconnect with backoff. "Unauthorized" is only ever
    /// concluded from a REST 401, so a server-side hiccup can never throw a
    /// ward PC back to the login window.
    /// </summary>
    public sealed class LiveSocket : IDisposable
    {
        private readonly Action<LiveEvent> _onEvent;
        private readonly Action<bool> _onStateChanged;
        private readonly string _wsUri;

        private ClientWebSocket? _socket;
        private CancellationTokenSource? _receiveLoopCts;
        private Timer? _reconnectTimer;
        private Timer? _heartbeatTimer;
        private int _attempt;
        private long _generation;
        private volatile bool _wanted;
        private bool _connected;
        private volatile string? _token;

        /// <param name="wsUri">e.g. <c>wss://nurcecall.boos.uz/ws/calls</c>.</param>
        public LiveSocket(string wsUri, Action<LiveEvent> onEvent, Action<bool> onStateChanged)
        {
            _wsUri = wsUri;
            _onEvent = onEvent;
            _onStateChanged = onStateChanged;
        }

        public bool Connected => _connected;

        /// <summary>True once this OS has turned out to have no WebSocket support at all (Windows 7) -- see the class comment.</summary>
        public bool Unsupported { get; private set; }

        /// <summary>
        /// Reconnect delay by attempt number: immediate-ish on the first
        /// retry (the usual cause is a phone/PC that just rejoined Wi-Fi, and
        /// the ward is uncovered until this succeeds), capped at 30s so a
        /// server down for an hour does not leave a PC waiting hours after it
        /// comes back. A negative attempt is treated as 0 rather than
        /// indexing out of range -- an index error here would take out the
        /// reconnect loop for good.
        /// </summary>
        public static TimeSpan Backoff(int attempt)
        {
            int[] steps = { 1, 2, 5, 10, 20, 30 };
            var i = attempt < 0 ? 0 : attempt >= steps.Length ? steps.Length - 1 : attempt;
            return TimeSpan.FromSeconds(steps[i]);
        }

        public void Connect(string token)
        {
            _token = token;
            _wanted = true;
            _attempt = 0;
            _ = OpenAsync();
        }

        /// <summary>
        /// The token the NEXT reconnect authenticates with. The session is
        /// renewed in the background long before it expires; without this
        /// a socket would keep presenting the token it was first given and
        /// start being refused on reconnect once that one ran out.
        /// </summary>
        public void UpdateToken(string token) => _token = token;

        private async Task OpenAsync()
        {
            // Bumped before the teardown, not after: whatever the old
            // connection's loops report while being torn down is then
            // already stale and cannot schedule a second reconnect.
            var generation = Interlocked.Increment(ref _generation);
            Teardown();
            var token = _token;
            if (!_wanted || token == null) return;

            try
            {
                // Constructed inside the try: on Windows 7 this very line is
                // what throws (see the class comment).
                var socket = new ClientWebSocket();
                socket.Options.AddSubProtocol("bearer");
                socket.Options.AddSubProtocol(token);
                _socket = socket;

                using var connectCts = new CancellationTokenSource(TimeSpan.FromSeconds(10));
                await socket.ConnectAsync(new Uri(_wsUri), connectCts.Token).ConfigureAwait(false);
                if (!_wanted || generation != _generation) return;

                // _attempt is NOT reset here but on the first frame or ping
                // that proves the connection is real (see OnMessage /
                // SendPing): the server accepts a socket before it rejects
                // it (close 4401/4503), and resetting on accept alone would
                // turn that into a reconnect every second, forever.
                SetConnected(true);

                var receiveCts = new CancellationTokenSource();
                _receiveLoopCts = receiveCts;
                _ = ReceiveLoopAsync(socket, generation, receiveCts.Token);

                // A ping every 25s: cheap, and a dead socket that never sends
                // or receives otherwise looks alive to this process for a
                // long time (TCP keepalive on some networks is much slower
                // than that to notice).
                _heartbeatTimer = new Timer(_ => SendPing(socket, generation), null,
                    TimeSpan.FromSeconds(25), TimeSpan.FromSeconds(25));

                // Dispose() or a drop may have torn down while the lines
                // above were still storing the loop and the timer; what
                // they stored after that teardown would never be released.
                if (!_wanted || generation != _generation) Teardown();
            }
            catch (PlatformNotSupportedException e)
            {
                // Windows 7. Retrying cannot help -- the OS component is not
                // there -- so stop for good and let the poll carry the ward.
                _wanted = false;
                Unsupported = true;
                AppLog.Write("WebSocket bu Windows versiyasida yo'q (Windows 7) -- chaqiruvlar faqat so'rov (polling) orqali keladi.", e);
            }
            catch
            {
                Dropped(generation);
            }
        }

        private async void SendPing(ClientWebSocket socket, long generation)
        {
            try
            {
                var bytes = Encoding.UTF8.GetBytes("ping");
                await socket.SendAsync(new ArraySegment<byte>(bytes), WebSocketMessageType.Text, true, CancellationToken.None)
                    .ConfigureAwait(false);
                if (generation == _generation) _attempt = 0;
            }
            catch
            {
                Dropped(generation);
            }
        }

        private async Task ReceiveLoopAsync(ClientWebSocket socket, long generation, CancellationToken ct)
        {
            var buffer = new byte[8192];
            try
            {
                while (!ct.IsCancellationRequested && socket.State == WebSocketState.Open)
                {
                    using var ms = new System.IO.MemoryStream();
                    WebSocketReceiveResult result;
                    do
                    {
                        result = await socket.ReceiveAsync(new ArraySegment<byte>(buffer), ct).ConfigureAwait(false);
                        if (result.MessageType == WebSocketMessageType.Close)
                        {
                            // Logged, never acted on: 4401 and 4503 alike just
                            // reconnect (see the class comment).
                            AppLog.Write($"WebSocket server tomonidan yopildi (kod {(int?)result.CloseStatus}).");
                            throw new WebSocketException("closed");
                        }
                        ms.Write(buffer, 0, result.Count);
                    } while (!result.EndOfMessage);

                    if (!_wanted || generation != _generation) return;
                    _attempt = 0;
                    OnMessage(Encoding.UTF8.GetString(ms.ToArray()));
                }
            }
            catch
            {
                // Falls through to Dropped below.
            }
            // However the loop ended -- a close frame, a reset, the socket
            // leaving the Open state -- the connection is gone and has to be
            // reported. Leaving that to the next ping alone meant up to 25s
            // (or longer, after a close frame) of a dead socket still
            // counted as live. Dropped ignores a stale generation, so a
            // loop stopped by our own teardown reports nothing.
            Dropped(generation);
        }

        private void OnMessage(string raw)
        {
            var e = LiveEvent.Other;
            try
            {
                var decoded = JObject.Parse(raw);
                var type = decoded["type"]?.ToString();
                e = type switch
                {
                    "new_call" => LiveEvent.NewCall,
                    "ack" => LiveEvent.Acknowledged,
                    _ => LiveEvent.Other,
                };
            }
            catch
            {
                // Not JSON, or not an object -- reported as Other rather than
                // dropping the connection over one malformed frame.
            }
            _onEvent(e);
        }

        private void Dropped(long generation)
        {
            if (!_wanted) return;
            // Compare-and-bump in one step: the ping and the receive loop
            // can both notice the same dead connection at the same moment,
            // and only one of them may schedule the reconnect. It also means
            // a late send/receive/connect failure cannot re-trigger this.
            if (Interlocked.CompareExchange(ref _generation, generation + 1, generation) != generation) return;
            Teardown();
            SetConnected(false);
            var delay = Backoff(_attempt++);
            _reconnectTimer = new Timer(_ => { _ = OpenAsync(); }, null, delay, Timeout.InfiniteTimeSpan);
        }

        private void SetConnected(bool value)
        {
            if (_connected == value) return;
            _connected = value;
            _onStateChanged(value);
        }

        /// <summary>
        /// Safe to call from several threads at once -- a failed ping, the
        /// receive loop ending and Dispose() can all arrive here together.
        /// Each resource is taken out of its field atomically, so exactly
        /// one caller disposes it, and each disposal is best-effort on its
        /// own: an ObjectDisposedException out of here would be unhandled
        /// on a timer thread, which ends the process.
        /// </summary>
        private void Teardown()
        {
            var heartbeat = Interlocked.Exchange(ref _heartbeatTimer, null);
            var reconnect = Interlocked.Exchange(ref _reconnectTimer, null);
            var receiveCts = Interlocked.Exchange(ref _receiveLoopCts, null);
            var socket = Interlocked.Exchange(ref _socket, null);
            try { heartbeat?.Dispose(); } catch { }
            try { reconnect?.Dispose(); } catch { }
            try { receiveCts?.Cancel(); } catch { }
            try { receiveCts?.Dispose(); } catch { }
            try { socket?.Abort(); } catch { }
            try { socket?.Dispose(); } catch { }
        }

        public void Dispose()
        {
            _wanted = false;
            Interlocked.Increment(ref _generation);
            Teardown();
            SetConnected(false);
        }
    }
}
