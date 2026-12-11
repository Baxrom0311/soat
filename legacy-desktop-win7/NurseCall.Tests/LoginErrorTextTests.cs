using System;
using System.Net.Http;
using System.Threading.Tasks;
using Newtonsoft.Json.Linq;
using NurseCall.Core;
using Xunit;

namespace NurseCall.Tests
{
    public class LoginErrorTextTests
    {
        [Fact]
        public void OnlyA401SaysTheEmailOrPasswordIsWrong()
        {
            Assert.Equal(LoginErrorText.WrongCredentials, LoginErrorText.For(new ApiException(401, "x")));
            foreach (var status in new[] { 400, 403, 422, 429, 500, 502, 503 })
            {
                Assert.NotEqual(LoginErrorText.WrongCredentials, LoginErrorText.For(new ApiException(status, "x")));
            }
        }

        [Fact]
        public void EachKindOfFailureHasItsOwnText()
        {
            Assert.Equal(LoginErrorText.TooManyAttempts, LoginErrorText.For(new ApiException(429, "x")));
            Assert.Equal(LoginErrorText.Forbidden, LoginErrorText.For(new ApiException(403, "x")));
            Assert.Equal(LoginErrorText.InvalidInput, LoginErrorText.For(new ApiException(422, "x")));
            Assert.Equal(LoginErrorText.ServerFault, LoginErrorText.For(new ApiException(500, "x")));
            Assert.Equal(LoginErrorText.ServerFault, LoginErrorText.For(new ApiException(503, "x")));
        }

        /// <summary>A 401 page from something in between is not the backend judging the password.</summary>
        [Fact]
        public void A401NotWrittenByTheBackendIsNotBlamedOnThePassword()
        {
            var foreign = new ApiException(401, "Server xatosi (401)", fromBackend: false);
            Assert.False(foreign.IsUnauthorized);
            Assert.Equal(LoginErrorText.ServerFault, LoginErrorText.For(foreign));
            Assert.True(new ApiException(401, "x").IsUnauthorized);
            Assert.False(new ApiException(403, "x").IsUnauthorized);
        }

        [Fact]
        public void OnlyADetailObjectCountsAsTheBackendsOwnError()
        {
            Assert.True(ApiClient.IsBackendError(JToken.Parse("{\"detail\":\"Invalid or expired token\"}")));
            Assert.True(ApiClient.IsBackendError(JToken.Parse("{\"detail\":[{\"msg\":\"x\"}]}")));
            Assert.False(ApiClient.IsBackendError(null));
            Assert.False(ApiClient.IsBackendError(JToken.Parse("[1,2]")));
            Assert.False(ApiClient.IsBackendError(JToken.Parse("{\"error\":\"unauthorized\"}")));
        }

        [Fact]
        public void ANetworkFailureIsNotBlamedOnThePassword()
        {
            Assert.Equal(LoginErrorText.Unreachable, LoginErrorText.For(new HttpRequestException("down")));
            Assert.Equal(LoginErrorText.Unreachable, LoginErrorText.For(new TaskCanceledException()));
        }
    }

    /// <summary>
    /// <c>detail</c> is a string for the backend's own errors and a list of
    /// objects for FastAPI's validation errors; neither may throw.
    /// </summary>
    public class ApiDetailTests
    {
        [Fact]
        public void AStringDetailIsUsedAsIs()
        {
            Assert.Equal("Xona band", ApiClient.DetailOf(JToken.Parse("{\"detail\":\"Xona band\"}"), 409));
        }

        [Fact]
        public void AValidationListYieldsItsFirstMessage()
        {
            var body = JToken.Parse("{\"detail\":[{\"loc\":[\"body\",\"email\"],\"msg\":\"value is not a valid email address\",\"type\":\"value_error\"}]}");
            Assert.Equal("value is not a valid email address", ApiClient.DetailOf(body, 422));
        }

        [Fact]
        public void AListOfPlainStringsYieldsItsFirstOne()
        {
            Assert.Equal("birinchi", ApiClient.DetailOf(JToken.Parse("{\"detail\":[\"birinchi\",\"ikkinchi\"]}"), 422));
        }

        [Fact]
        public void AnythingElseFallsBackToTheStatusCode()
        {
            Assert.Equal("Server xatosi (500)", ApiClient.DetailOf(null, 500));
            Assert.Equal("Server xatosi (500)", ApiClient.DetailOf(JToken.Parse("[1,2]"), 500));
            Assert.Equal("Server xatosi (500)", ApiClient.DetailOf(JToken.Parse("{}"), 500));
            Assert.Equal("Server xatosi (422)", ApiClient.DetailOf(JToken.Parse("{\"detail\":[]}"), 422));
            Assert.Equal("Server xatosi (422)", ApiClient.DetailOf(JToken.Parse("{\"detail\":{\"a\":1}}"), 422));
            Assert.Equal("Server xatosi (422)", ApiClient.DetailOf(JToken.Parse("{\"detail\":\"\"}"), 422));
        }

        [Fact]
        public void TheExceptionKeepsTheDetailWithoutTheStatusPrefix()
        {
            var e = new ApiException(409, "Xona band");
            Assert.Equal("Xona band", e.Detail);
            Assert.Equal(409, e.Status);
        }
    }
}
