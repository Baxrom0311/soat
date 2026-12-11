using System.Collections.Generic;
using System.Linq;

namespace NurseCall.Core
{
    /// <summary>
    /// Keeps the calls screen's floor filter honest. Pure on purpose, same
    /// as <see cref="AlarmLogic"/>: the window is a thin shell around this.
    /// </summary>
    public static class FloorFilter
    {
        /// <summary>
        /// The filter that should be in force given the floors that
        /// currently have a waiting call. A selected floor is kept only
        /// while the chips that could clear it are on screen (more than one
        /// floor waiting) and that floor still has a call. Otherwise it
        /// falls back to null ("Barchasi"): a filter left pointing at a
        /// floor nobody is waiting on hides every other call behind chips
        /// that are no longer there to undo it.
        /// </summary>
        public static int? Normalize(int? selected, IEnumerable<int> floorsWithCalls)
        {
            if (selected == null) return null;
            var floors = new HashSet<int>(floorsWithCalls);
            if (floors.Count <= 1) return null;
            return floors.Contains(selected.Value) ? selected : null;
        }
    }
}
