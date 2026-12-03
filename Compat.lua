--[[
	Scrollable Quest Tracker - client compatibility

	Holds the choices that can differ between game clients.
	Supported clients:
	  - WoW Forever   (1.60.x, Interface 160xx)
	  - Retail WoW    (12.1.7+, Interface 1201xx)

	As of retail 12.1.7, the objective tracker code (ObjectiveTrackerFrameMixin and
	ObjectiveTrackerContainerMixin) is identical in both clients, so the addon uses the same hook
	everywhere: ObjectiveTrackerFrameMixin:Update() ends every layout pass by calling
	self:UpdateHeaderPosition(). It is called through method lookup on the frame, so
	hooksecurefunc on it also catches the deferred "dirty" updates (whose closure holds the original
	Update function).

	Retail before 12.1.7 had no UpdateHeaderPosition; there, ObjectiveTrackerContainerMixin:Update()
	ends by calling self:Show(), which is the fallback below.
]]

local _, ns = ...;

-- Name of the tracker method that is called at the end of every layout pass.
function ns.GetLayoutHookMethod(tracker)
	if tracker.UpdateHeaderPosition then
		return "UpdateHeaderPosition";
	end
	return "Show";
end
