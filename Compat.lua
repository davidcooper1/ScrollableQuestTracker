--[[
	Scrollable Quest Tracker - client compatibility

	Detects which game client the addon is running in, and holds every choice that depends on it.
	Supported clients:
	  - WoW Forever   (1.60.x, Interface 160xx)
	  - Retail WoW    (12.x,   Interface 12xxxx)

	Differences found by comparing the two clients' interface code:

	  1. "A tracker layout pass just finished" hook point.
	     - WoW Forever: ObjectiveTrackerFrameMixin:Update() ends by calling
	       self:UpdateHeaderPosition() (it also positions the header for gamepad/top-padding
	       providers).
	     - Retail: there is no UpdateHeaderPosition. ObjectiveTrackerContainerMixin:Update() ends by
	       anchoring the modules and the background (NineSlice), then calls self:Show().
	     Both are called through method lookup on the frame, so hooksecurefunc on them also catches
	     the deferred "dirty" updates (whose closure holds the original Update function).

	  2. Top padding. WoW Forever computes topModulePadding (38 + top-padding providers); retail uses a
	     fixed 38 from XML. The addon only reads tracker.topModulePadding, so no branch is needed.

	Everything else the addon uses is identical in both clients: the Edit Mode tracker system and
	settings dialog, the default-position (right-managed) container sizing, MinimalScrollBar,
	MinimalSliderWithSteppers, PixelUtil and the math helpers.
]]

local _, ns = ...;

local _, _, _, tocVersion = GetBuildInfo();
ns.TOC_VERSION = tocVersion or 0;

ns.IS_RETAIL = ns.TOC_VERSION >= 100000;
ns.IS_FOREVER = ns.TOC_VERSION >= 16000 and ns.TOC_VERSION < 20000;

if ns.IS_RETAIL then
	ns.CLIENT_NAME = "Retail";
elseif ns.IS_FOREVER then
	ns.CLIENT_NAME = "WoW Forever";
else
	ns.CLIENT_NAME = "Unknown";
end

-- Name of the tracker method that is called at the end of every layout pass (see 1. above).
-- Falls back to feature detection on clients we haven't seen.
function ns.GetLayoutHookMethod(tracker)
	if ns.IS_RETAIL then
		return "Show";
	end
	if tracker.UpdateHeaderPosition then
		return "UpdateHeaderPosition";
	end
	return "Show";
end
