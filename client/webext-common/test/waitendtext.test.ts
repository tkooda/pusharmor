// The end of a long wait from the relay server: "Mon, Nov 30th @ 10:00 am" in local time, the same words as the other clients.
import assert from "node:assert/strict";
import { test } from "node:test";
import { relayWaitText, waitEndText } from "../src/model/filerules.ts";

test("a long wait names its local end time as weekday, month, ordinal day, and 12-hour time", () => {
  const now = new Date(2026, 10, 28, 10, 0).getTime();
  assert.equal(relayWaitText(172_800, now), "The relay server asked to wait. Try again after Mon, Nov 30th @ 10:00 am.");
  assert.equal(relayWaitText(10_800, now), "The relay server asked to wait. Try again after Sat, Nov 28th @ 1:00 pm.");
  for (const [d, suf] of [[1, "st"], [2, "nd"], [3, "rd"], [4, "th"], [11, "th"], [12, "th"], [13, "th"], [21, "st"], [22, "nd"], [23, "rd"], [31, "st"]] as const)
    assert.equal(waitEndText(new Date(2026, 11, d, 9, 5)).split(", ")[1], "Dec " + d + suf + " @ 9:05 am");
  assert.equal(waitEndText(new Date(2026, 11, 1, 12, 0)), "Tue, Dec 1st @ 12:00 pm");
  assert.equal(waitEndText(new Date(2026, 11, 2, 0, 0)), "Wed, Dec 2nd @ 12:00 am");
  assert.equal(waitEndText(new Date(2026, 11, 3, 23, 59)), "Thu, Dec 3rd @ 11:59 pm");
  assert.equal(waitEndText(new Date(2026, 11, 3, 7, 30)), "Thu, Dec 3rd @ 7:30 am");
});
