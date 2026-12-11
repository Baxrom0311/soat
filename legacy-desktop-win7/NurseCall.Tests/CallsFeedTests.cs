using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using NurseCall.Calls;
using NurseCall.Core;
using Xunit;

namespace NurseCall.Tests
{
    /// <summary>
    /// The feed against a scripted server. On Windows 7 there is no socket,
    /// so the poll these tests exercise is the only way a call reaches the
    /// board -- it must not be able to starve itself or fail silently.
    /// </summary>
    public class CallsFeedTests
    {
        private const string OneCall =
            "[{\"call_id\":7,\"room_number\":\"12\",\"floor\":2,\"created_at\":\"2026-01-01T10:00:00Z\",\"status\":\"active\"}]";

        /// <summary>Answers /calls/active from a script (then with <see cref="OneCall"/>), everything else with something harmless.</summary>
        private sealed class FakeServer : HttpMessageHandler
        {
            private readonly Queue<Func<Task<HttpResponseMessage>>> _script = new Queue<Func<Task<HttpResponseMessage>>>();
            private int _activeRequests;

            public int ActiveRequests => Volatile.Read(ref _activeRequests);

            public void Enqueue(Func<Task<HttpResponseMessage>> answer)
            {
                lock (_script) _script.Enqueue(answer);
            }

            public static Task<HttpResponseMessage> Json(string body, HttpStatusCode status = HttpStatusCode.OK) =>
                Task.FromResult(Response(body, status));

            public static HttpResponseMessage Response(string body, HttpStatusCode status = HttpStatusCode.OK) =>
                new HttpResponseMessage(status) { Content = new StringContent(body, Encoding.UTF8, "application/json") };

            protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
            {
                var path = request.RequestUri!.AbsolutePath;
                if (path == "/api/v1/calls/active")
                {
                    Interlocked.Increment(ref _activeRequests);
                    Func<Task<HttpResponseMessage>>? next = null;
                    lock (_script)
                    {
                        if (_script.Count > 0) next = _script.Dequeue();
                    }
                    return next != null ? next() : Json(OneCall);
                }
                if (path.EndsWith("/ack"))
                {
                    return Json("{\"call_id\":99,\"status\":\"acknowledged\",\"acknowledged_at\":\"2026-01-01T10:00:05Z\"}");
                }
                if (path == "/api/v1/calls/history") return Json("[]");
                if (path == "/api/v1/clinic/me") return Json("{\"name\":\"Sinov klinikasi\"}");
                if (path == "/api/v1/clinic/billing-notice") return Json("{\"warn\":false,\"blocked\":false,\"days_left\":null}");
                return Json("{}");
            }
        }

        private static void WaitUntil(Func<bool> condition, string what)
        {
            var deadline = DateTime.UtcNow.AddSeconds(4);
            while (!condition())
            {
                if (DateTime.UtcNow > deadline) throw new Xunit.Sdk.XunitException("kutilgan holat yuz bermadi: " + what);
                Thread.Sleep(10);
            }
        }

        /// <summary>
        /// The starvation bug: every refresh used to start its own request
        /// and supersede the one before it, so on a link slower than the
        /// poll no answer was ever applied. Now a second refresh starts no
        /// second request, the slow answer IS applied, and exactly one more
        /// request follows it (what prompted the second refresh may be
        /// newer than the answer that was already on its way).
        /// </summary>
        [Fact]
        public void ARefreshWhileOneIsInFlightStartsNoSecondRequestAndTheSlowAnswerIsStillApplied()
        {
            var server = new FakeServer();
            var slow = new TaskCompletionSource<HttpResponseMessage>();
            server.Enqueue(() => slow.Task);
            var feed = new CallsFeed(new ApiClient(new HttpClient(server)), onUnauthorized: () => { });
            try
            {
                feed.Start(null);
                WaitUntil(() => server.ActiveRequests == 1, "birinchi so'rov");

                Assert.True(feed.RefreshAsync().IsCompleted);
                Assert.True(feed.RefreshAsync().IsCompleted);
                Assert.Equal(1, server.ActiveRequests);
                Assert.Empty(feed.Calls);

                slow.SetResult(FakeServer.Response(OneCall));

                WaitUntil(() => feed.Calls.Count == 1, "sekin javob qo'llanishi");
                Assert.True(feed.Reachable);
                Assert.False(feed.Loading);
                WaitUntil(() => server.ActiveRequests == 2, "navbatdagi bitta so'rov");
                Thread.Sleep(100);
                Assert.Equal(2, server.ActiveRequests);
                Assert.Single(feed.Calls);
            }
            finally
            {
                feed.Stop();
            }
        }

        /// <summary>
        /// A failure used to be dropped whenever anything had bumped the
        /// refresh sequence meanwhile -- which on a hanging link was always
        /// -- so the "server unreachable" banner never appeared. Here an
        /// acknowledge bumps it while the list request is still in flight.
        /// </summary>
        [Fact]
        public async Task AFailedRequestMarksTheServerUnreachableWhateverHappenedMeanwhile()
        {
            var server = new FakeServer();
            var hanging = new TaskCompletionSource<HttpResponseMessage>();
            server.Enqueue(() => hanging.Task);
            server.Enqueue(() => throw new HttpRequestException("down"));
            server.Enqueue(() => throw new HttpRequestException("down"));
            var feed = new CallsFeed(new ApiClient(new HttpClient(server)), onUnauthorized: () => { });
            try
            {
                feed.Start(null);
                WaitUntil(() => server.ActiveRequests == 1, "birinchi so'rov");

                await feed.AcknowledgeAsync(99);
                Assert.True(feed.Reachable);

                hanging.SetException(new TaskCanceledException());

                WaitUntil(() => !feed.Reachable, "Reachable = false");
                Assert.False(feed.Loading);
            }
            finally
            {
                feed.Stop();
            }
        }

        [Fact]
        public void A401StopsTheFeedAndReportsUnauthorizedOnce()
        {
            var server = new FakeServer();
            server.Enqueue(() => FakeServer.Json("{\"detail\":\"Invalid or expired token\"}", HttpStatusCode.Unauthorized));
            var unauthorized = 0;
            var feed = new CallsFeed(new ApiClient(new HttpClient(server)),
                onUnauthorized: () => Interlocked.Increment(ref unauthorized));
            try
            {
                feed.Start(null);
                WaitUntil(() => Volatile.Read(ref unauthorized) == 1, "onUnauthorized");
                Thread.Sleep(100);
                Assert.Equal(1, Volatile.Read(ref unauthorized));
                Assert.True(feed.RefreshAsync().IsCompleted); // stopped: no further requests
                Assert.Equal(1, server.ActiveRequests);
            }
            finally
            {
                feed.Stop();
            }
        }

        /// <summary>
        /// A 401 that is not the backend's own JSON -- an intermediary's
        /// HTML page, a captive portal -- says nothing about this session.
        /// It must show as an outage and leave the ward PC signed in.
        /// </summary>
        [Theory]
        [InlineData("<html><body><h1>401 Authorization Required</h1></body></html>", "text/html")]
        [InlineData("", "text/plain")]
        [InlineData("[1,2,3]", "application/json")]
        [InlineData("{\"error\":\"unauthorized\"}", "application/json")]
        public void A401ThatIsNotTheBackendsOwnErrorIsUnreachableNotUnauthorized(string body, string mediaType)
        {
            var server = new FakeServer();
            server.Enqueue(() => Task.FromResult(new HttpResponseMessage(HttpStatusCode.Unauthorized)
            {
                Content = new StringContent(body, Encoding.UTF8, mediaType),
            }));
            var unauthorized = 0;
            var feed = new CallsFeed(new ApiClient(new HttpClient(server)),
                onUnauthorized: () => Interlocked.Increment(ref unauthorized));
            try
            {
                feed.Start(null);
                WaitUntil(() => !feed.Reachable, "Reachable = false");
                Thread.Sleep(100);
                Assert.Equal(0, Volatile.Read(ref unauthorized));
                // Still running: the next refresh goes out and heals the board.
                feed.RefreshAsync();
                WaitUntil(() => feed.Reachable && feed.Calls.Count == 1, "keyingi so'rov qo'llanishi");
            }
            finally
            {
                feed.Stop();
            }
        }

        /// <summary>A 5xx (or nginx's HTML error page) is an outage, never a dead session.</summary>
        [Fact]
        public void AServerErrorIsUnreachableNotUnauthorized()
        {
            var server = new FakeServer();
            server.Enqueue(() => Task.FromResult(new HttpResponseMessage(HttpStatusCode.BadGateway)
            {
                Content = new StringContent("<html><body>502 Bad Gateway</body></html>", Encoding.UTF8, "text/html"),
            }));
            var unauthorized = 0;
            var feed = new CallsFeed(new ApiClient(new HttpClient(server)),
                onUnauthorized: () => Interlocked.Increment(ref unauthorized));
            try
            {
                feed.Start(null);
                WaitUntil(() => !feed.Reachable, "Reachable = false");
                Assert.Equal(0, Volatile.Read(ref unauthorized));
            }
            finally
            {
                feed.Stop();
            }
        }
    }
}
