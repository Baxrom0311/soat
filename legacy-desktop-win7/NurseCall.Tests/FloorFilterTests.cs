using NurseCall.Core;
using Xunit;

namespace NurseCall.Tests
{
    /// <summary>
    /// The floor filter must never be left hiding calls behind chips that
    /// are no longer on screen to clear it.
    /// </summary>
    public class FloorFilterTests
    {
        [Fact]
        public void NoFilterStaysNoFilter()
        {
            Assert.Null(FloorFilter.Normalize(null, new[] { 1, 2 }));
            Assert.Null(FloorFilter.Normalize(null, new int[0]));
        }

        [Fact]
        public void AFilterIsKeptWhileItsFloorStillHasACallAndTheChipsAreShown()
        {
            Assert.Equal(2, FloorFilter.Normalize(2, new[] { 1, 2, 2, 3 }));
        }

        [Fact]
        public void TheFilterIsDroppedWhenItsFloorHasNoCallsLeft()
        {
            Assert.Null(FloorFilter.Normalize(2, new[] { 1, 3 }));
        }

        /// <summary>
        /// The bug this exists for: floors 1 and 2 waiting, "2-qavat"
        /// picked, the floor-2 call answered. One floor left means no chips
        /// -- and the floor-1 call must be back on screen, not filtered out.
        /// </summary>
        [Fact]
        public void TheFilterIsDroppedWhenOnlyOneFloorIsLeftSoNoChipsAreShown()
        {
            Assert.Null(FloorFilter.Normalize(2, new[] { 1 }));
            Assert.Null(FloorFilter.Normalize(2, new[] { 2 }));
            Assert.Null(FloorFilter.Normalize(2, new[] { 2, 2 }));
        }

        [Fact]
        public void TheFilterIsDroppedOnAnEmptyBoard()
        {
            Assert.Null(FloorFilter.Normalize(2, new int[0]));
        }
    }
}
