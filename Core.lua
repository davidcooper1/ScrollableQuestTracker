--[[
	Scrollable Quest Tracker - Core

	How it works
	------------
	The default tracker (ObjectiveTrackerFrame) lays out its modules top to bottom and stops
	("truncates") once it runs out of height. This addon:

	  1. Gives the tracker frame enough height that it never truncates while you're playing.
	  2. Moves the tracker's modules into a ScrollFrame (a clipped viewport) that sits under the
	     tracker header and is never taller than Blizzard's own Height setting
	     (or, in the default position, the space Blizzard gives the tracker there).
	  3. Adds a minimal scroll bar next to the viewport that fades in while you scroll.

	In Edit Mode the tracker keeps Blizzard's own size (the Height setting), so the selection box you drag around
	shows the real footprint of the tracker.

	Taint safety
	------------
	The quest item buttons in the tracker call a protected function when clicked, so Blizzard's
	tracker code must never run "tainted". To keep it clean this file:
	  - never replaces or calls Blizzard's tracker / Edit Mode Lua functions that change state;
	    it only post-hooks them with hooksecurefunc and reads their values;
	  - never writes fields onto Blizzard frames or tables;
	  - only changes Blizzard frames through C-side widget methods (SetHeight, SetPoint,
	    SetParent, SetClampRectInsets), which don't carry taint.
	Blizzard then reacts to the size change itself (OnSizeChanged -> its own update).
]]

local ADDON_NAME, ns = ...;

ns.DEFAULTS = {
	enabled = true,
	alwaysShowScrollBar = false,
	skinStyle = "dark",
	backgroundOpacity = 60,
};

-- Display styles (Skin.lua). Saved as these strings.
ns.STYLE_BLIZZARD = "blizzard";
ns.STYLE_DARK = "dark";
ns.STYLE_MASQUE = "masque";
ns.STYLES = { ns.STYLE_BLIZZARD, ns.STYLE_DARK, ns.STYLE_MASQUE };

-- Blizzard's own fallback when the tracker has no Height setting yet.
local BLIZZARD_DEFAULT_HEIGHT = 800;

-- Viewport clip margins around the tracker's own width. POI buttons and some header art hang
-- past the tracker's left/right edges, so the clip region is wider than the tracker.
local CLIP_LEFT = 45;
local CLIP_RIGHT = 20;

local SCROLLBAR_OFFSET_X = 8;			-- gap between the tracker's right edge and the scroll bar
local SCROLLBAR_MIN_VIEW_HEIGHT = 60;	-- don't show a bar on tiny viewports (steppers need room)
-- The scroll bar ends this far above the bottom of the visible list. Keeps its down arrow clear of
-- the border's bottom-right corner, including curved Masque frames (whose outer corner is
-- transparent), for every style.
local SCROLLBAR_BOTTOM_INSET = 8;
local WHEEL_STEP = 40;					-- pixels scrolled per mouse wheel notch

local LAYOUT_SLACK = 200;				-- extra room so a new objective line doesn't truncate before we grow
local SHRINK_HYSTERESIS = 400;			-- only shrink the frame when it's this much bigger than needed
local GROW_STEP = 400;
local MAX_FRAME_HEIGHT = 8000;

local FADE_IN_TIME = 0.15;
local FADE_OUT_TIME = 0.4;
local IDLE_BEFORE_FADE = 1.5;

local db;
local tracker;
local viewport, scrollChild, barHolder, scrollBar, fader;

local active = false;
local anchorConverted = false;
-- True while the tracker is held with the mouse in Edit Mode. Edit Mode saves the position from the
-- frame's own size and anchor, so for that moment the tracker goes back to Blizzard's size and
-- saved anchor; the rest of the time it looks the same in Edit Mode as while playing.
local holding = false;
-- True right after turning off, until Blizzard has laid the tracker out again at its own height.
local restorePending = false;
local lastTargetHeight = nil;
local scrollRange = 0;
local canScroll = false;
local syncingBar = false;
local fadeTarget = 0;
local idleTime = 0;
local reparentedModules = {};

-- ***********************************************************************************************
-- Helpers
-- ***********************************************************************************************


local function IsTrackerInitialized()
	return tracker and tracker.IsInitialized and tracker:IsInitialized();
end

-- In the default position the tracker lives in RightManagedFrameContainer, which has a fixed height
-- (screen height minus the minimap and a margin). Blizzard's UpdateHeight() fills the tracker down to
-- the bottom of that container: containerHeight + offsetY of the tracker's anchor. Same formula here,
-- read-only, so the visible list can end at the same place.
local function GetDefaultPositionSpace()
	local _, _, _, _, offsetY = tracker:GetPoint(1);
	local parent = tracker:GetParent();
	if not (offsetY and parent) then
		return nil;
	end
	return math.max(parent:GetHeight() + offsetY, 20);
end

local function ShouldBeActive()
	-- Works in both the default (screen-managed) position and a custom Edit Mode position.
	return db and db.enabled and IsTrackerInitialized();
end

-- The tallest the tracker gets: Blizzard's own Height setting from the tracker's Edit Mode panel
-- (saved per layout). In the default position, where Blizzard hides that setting, it's the space
-- Blizzard gives the tracker there, so the list ends where the default tracker would.
local function GetMaxHeight()
	if tracker:IsInDefaultPosition() then
		return GetDefaultPositionSpace() or BLIZZARD_DEFAULT_HEIGHT;
	end
	return tracker.editModeHeight or BLIZZARD_DEFAULT_HEIGHT;
end

local function GetModules()
	return tracker.modules or {};
end

-- Mirrors ObjectiveTrackerContainerMixin:Update(): modules with contents are stacked top to bottom
-- with moduleSpacing between them.
local function GetModuleStack()
	local firstModule, lastModule;
	local stackHeight = 0;
	local truncated = false;
	local spacing = tracker.moduleSpacing or 10;

	for _, module in ipairs(GetModules()) do
		if module:GetContentsHeight() > 0 then
			if firstModule then
				stackHeight = stackHeight + spacing;
			end
			firstModule = firstModule or module;
			lastModule = module;
			stackHeight = stackHeight + module:GetHeight();
		end
		if module:IsTruncated() then
			truncated = true;
		end
	end

	return firstModule, lastModule, stackHeight, truncated;
end

local function GetMustFitHeight()
	local height = 0;
	for _, module in ipairs(GetModules()) do
		if module.mustFit then
			height = height + module:GetContentsHeight();
		end
	end
	return height;
end

-- The height the tracker has while in Edit Mode; also its "logical" height for anchoring.
local function GetEditModeTrackerHeight()
	return math.max(GetMaxHeight(), GetMustFitHeight());
end

-- ***********************************************************************************************
-- Tracker anchoring
-- ***********************************************************************************************

-- The top point on the same side as a bottom or middle anchor point.
local TOP_POINT = {
	BOTTOMLEFT = "TOPLEFT", LEFT = "TOPLEFT",
	BOTTOM = "TOP", CENTER = "TOP",
	BOTTOMRIGHT = "TOPRIGHT", RIGHT = "TOPRIGHT",
};

-- Outside Edit Mode the tracker frame can be much taller than what's visible. If it's anchored by
-- its bottom or center, growing it would push the visible part upward, so while active we pin it
-- by its top at the same on-screen spot. Uses the original C widget methods saved by Edit Mode
-- (SetPointBase / ClearAllPointsBase) so Edit Mode's own Lua bookkeeping isn't touched.
local function EnsureTopAnchor()
	-- In the default position the frame manager anchors the tracker by its top already.
	if tracker:IsInDefaultPosition() or not (tracker.SetPointBase and tracker.ClearAllPointsBase) then
		return;
	end

	local point = tracker:GetPoint(1);
	if not point or point:find("TOP") then
		return;
	end

	local logicalHeight = GetEditModeTrackerHeight();

	-- Preferred: the same anchor as the saved layout (same frame, same corner, same offsets), just
	-- moved from the bottom/middle to the top. Like Blizzard's own anchor, this stays in the right
	-- place when the UI scale or screen size changes.
	local systemInfo = tracker.systemInfo;
	local anchorInfo = systemInfo and systemInfo.anchorInfo;
	local anchorInfo2 = systemInfo and systemInfo.anchorInfo2;
	local topPoint = TOP_POINT[point];
	if topPoint and anchorInfo and anchorInfo.point == point and not (anchorInfo2 and anchorInfo2.point) then
		local scale = tracker:GetScale();
		local rise = point:find("BOTTOM") and logicalHeight or (logicalHeight / 2);
		tracker:ClearAllPointsBase();
		tracker:SetPointBase(topPoint, anchorInfo.relativeTo, anchorInfo.relativePoint,
			anchorInfo.offsetX / scale, (anchorInfo.offsetY / scale) + rise);
		anchorConverted = true;
		return;
	end

	-- Otherwise pin the top-left to the spot it's at now.
	local left, bottom = tracker:GetLeft(), tracker:GetBottom();
	if not (left and bottom) then
		return;
	end

	local top;
	if point:find("BOTTOM") then
		top = bottom + logicalHeight;
	else
		local _, centerY = tracker:GetCenter();
		top = centerY + (logicalHeight / 2);
	end

	tracker:ClearAllPointsBase();
	tracker:SetPointBase("TOPLEFT", UIParent, "BOTTOMLEFT", left, top);
	anchorConverted = true;
end

-- Put the tracker back on the anchor saved in the Edit Mode layout.
local function RestoreSavedAnchor()
	if not anchorConverted then
		return;
	end
	anchorConverted = false;

	if not (tracker.SetPointBase and tracker.ClearAllPointsBase) or tracker:IsInDefaultPosition() then
		return;
	end

	local systemInfo = tracker.systemInfo;
	local anchorInfo = systemInfo and systemInfo.anchorInfo;
	if not anchorInfo then
		return;
	end

	local scale = tracker:GetScale();
	tracker:ClearAllPointsBase();
	tracker:SetPointBase(anchorInfo.point, anchorInfo.relativeTo, anchorInfo.relativePoint, anchorInfo.offsetX / scale, anchorInfo.offsetY / scale);

	local anchorInfo2 = systemInfo.anchorInfo2;
	if anchorInfo2 and anchorInfo2.point then
		tracker:SetPointBase(anchorInfo2.point, anchorInfo2.relativeTo, anchorInfo2.relativePoint, anchorInfo2.offsetX / scale, anchorInfo2.offsetY / scale);
	end
end

-- ***********************************************************************************************
-- Tracker height
-- ***********************************************************************************************

local function ComputeTargetHeight(topPadding, contentHeight, truncated)
	local maxHeight = GetMaxHeight();

	if holding then
		return GetEditModeTrackerHeight();
	end

	local current = math.max(lastTargetHeight or maxHeight, maxHeight);

	if truncated then
		return math.min(MAX_FRAME_HEIGHT, current + math.max(GROW_STEP, maxHeight));
	end

	local needed = math.min(MAX_FRAME_HEIGHT, math.max(maxHeight, topPadding + contentHeight + LAYOUT_SLACK));
	if needed > current or (current - needed) > SHRINK_HYSTERESIS then
		return needed;
	end
	return current;
end

local function ApplyTrackerHeight(height)
	-- Only the top GetMaxHeight() of the frame is ever visible, so clamp-to-screen should only consider
	-- that part. A positive bottom inset moves the clamp rect's bottom edge up.
	local bottomInset = 0;
	if not holding then
		bottomInset = math.max(0, height - GetMaxHeight());
	end
	tracker:SetClampRectInsets(0, 0, 0, bottomInset);

	if math.abs(tracker:GetHeight() - height) > 0.5 then
		tracker:SetHeight(height);
		if ns.UpdateSelection then
			ns.UpdateSelection();
		end
	end
end

-- ***********************************************************************************************
-- Scroll bar
-- ***********************************************************************************************

local function IsScrollBarBusy()
	return scrollBar:IsMouseOver() or scrollBar:IsThumbMouseDown();
end

local function UpdateFader()
	if not canScroll then
		fader:Hide();
		scrollBar:SetAlpha(0);
		return;
	end

	if db.alwaysShowScrollBar then
		fader:Hide();
		scrollBar:SetAlpha(1);
		return;
	end

	if not fader:IsShown() then
		scrollBar:SetAlpha(0);
	end
end

function ns.RevealScrollBar()
	if not canScroll then
		return;
	end
	idleTime = 0;
	if db.alwaysShowScrollBar then
		scrollBar:SetAlpha(1);
		return;
	end
	fadeTarget = 1;
	fader:Show();
end

local function OnFaderUpdate(self, elapsed)
	local alpha = scrollBar:GetAlpha();

	if fadeTarget == 1 then
		alpha = math.min(1, alpha + (elapsed / FADE_IN_TIME));
		scrollBar:SetAlpha(alpha);

		if IsScrollBarBusy() then
			idleTime = 0;
		else
			idleTime = idleTime + elapsed;
		end

		if idleTime >= IDLE_BEFORE_FADE and not db.alwaysShowScrollBar then
			fadeTarget = 0;
		end
	else
		alpha = math.max(0, alpha - (elapsed / FADE_OUT_TIME));
		scrollBar:SetAlpha(alpha);
		if alpha <= 0 then
			self:Hide();
		end
	end
end

local function SyncScrollBar(viewHeight, contentHeight)
	syncingBar = true;
	local visibleExtent = (contentHeight > 0) and (viewHeight / contentHeight) or 1;
	scrollBar:SetVisibleExtentPercentage(visibleExtent);
	scrollBar:SetPanExtentPercentage((scrollRange > 0) and Saturate(WHEEL_STEP / scrollRange) or 0);
	local percentage = (scrollRange > 0) and (viewport:GetVerticalScroll() / scrollRange) or 0;
	scrollBar:SetScrollPercentage(percentage, true);
	syncingBar = false;
end

local function SetScrollOffset(offset)
	offset = Clamp(offset, 0, scrollRange);
	viewport:SetVerticalScroll(offset);

	syncingBar = true;
	scrollBar:SetScrollPercentage((scrollRange > 0) and (offset / scrollRange) or 0, true);
	syncingBar = false;
end

local function OnScrollBarScroll(_owner, percentage)
	if syncingBar then
		return;
	end
	viewport:SetVerticalScroll(Clamp(percentage * scrollRange, 0, scrollRange));
	ns.RevealScrollBar();
end

local function OnViewportMouseWheel(_self, delta)
	SetScrollOffset(viewport:GetVerticalScroll() - (delta * WHEEL_STEP));
	ns.RevealScrollBar();
end

-- ***********************************************************************************************
-- Frames
-- ***********************************************************************************************

local function CreateFrames()
	if viewport then
		return;
	end

	viewport = CreateFrame("ScrollFrame", nil, tracker);
	viewport:SetSize(1, 1);
	viewport:EnableMouseWheel(false);
	viewport:SetScript("OnMouseWheel", OnViewportMouseWheel);

	scrollChild = CreateFrame("Frame", nil, viewport);
	scrollChild:SetSize(1, 1);
	viewport:SetScrollChild(scrollChild);

	-- Holder gives the bar a frame level above the tracker contents.
	barHolder = CreateFrame("Frame", nil, tracker);
	barHolder:SetFrameLevel(tracker:GetFrameLevel() + 50);
	barHolder:SetAllPoints(tracker);

	scrollBar = CreateFrame("EventFrame", nil, barHolder, "MinimalScrollBar");
	scrollBar:SetPoint("TOPLEFT", viewport, "TOPRIGHT", SCROLLBAR_OFFSET_X - CLIP_RIGHT, 0);
	scrollBar:SetPoint("BOTTOMLEFT", viewport, "BOTTOMRIGHT", SCROLLBAR_OFFSET_X - CLIP_RIGHT, SCROLLBAR_BOTTOM_INSET);
	scrollBar:SetAlpha(0);
	scrollBar:Hide();
	scrollBar:RegisterCallback(ScrollBarMixin.Event.OnScroll, OnScrollBarScroll, ns);

	-- Mouse wheel over the bar itself scrolls too.
	scrollBar:EnableMouseWheel(true);
	scrollBar:SetScript("OnMouseWheel", function(_self, delta)
		OnViewportMouseWheel(viewport, delta);
	end);

	-- Hovering or pressing any part of the bar reveals it.
	for _, part in ipairs({ scrollBar.Track, scrollBar.Track.Thumb, scrollBar.Back, scrollBar.Forward }) do
		part:HookScript("OnEnter", ns.RevealScrollBar);
		part:HookScript("OnMouseDown", ns.RevealScrollBar);
	end

	fader = CreateFrame("Frame");
	fader:Hide();
	fader:SetScript("OnUpdate", OnFaderUpdate);

	if ns.SkinScrollBar then
		ns.SkinScrollBar(scrollBar);
	end
end

local function ReparentModules(parent)
	for _, module in ipairs(GetModules()) do
		if module:GetParent() ~= parent then
			module:SetParent(parent);
		end
		reparentedModules[module] = true;
	end
end

local function RestoreModules()
	for module in pairs(reparentedModules) do
		if module:GetParent() ~= tracker then
			module:SetParent(tracker);
		end
	end
	wipe(reparentedModules);
end

-- ***********************************************************************************************
-- Activation
-- ***********************************************************************************************

-- Second half of turning off: hand the modules back to the tracker. Runs after Blizzard's next layout
-- pass, once it has dropped whatever no longer fits at its own height.
local function FinishDeactivate()
	if not restorePending then
		return;
	end
	restorePending = false;

	RestoreModules();

	-- Same spot as while clipped (the scroll child's top is the tracker's top), now on the tracker.
	local firstModule = GetModuleStack();
	if firstModule then
		firstModule:SetPoint("TOP", tracker, "TOP", 0, -(tracker.topModulePadding or 0));
	end
	viewport:Hide();
end

local function Deactivate()
	if not active then
		return;
	end
	active = false;
	lastTargetHeight = nil;
	canScroll = false;
	scrollRange = 0;

	viewport:SetVerticalScroll(0);
	viewport:EnableMouseWheel(false);
	scrollBar:Hide();
	fader:Hide();

	-- Until Blizzard lays the tracker out again at its own height, the whole list is still there and
	-- would briefly show at full length. Keep it clipped to Blizzard's height instead: the viewport
	-- covers the tracker from its top edge, so the modules sit exactly where Blizzard puts them, and
	-- the background ends at the bottom of that height. FinishDeactivate then hands the modules back.
	local firstModule = GetModuleStack();
	local topPadding = tracker.topModulePadding or 0;
	viewport:ClearAllPoints();
	viewport:SetPoint("TOPLEFT", tracker, "TOPLEFT", -CLIP_LEFT, 0);
	viewport:SetPoint("TOPRIGHT", tracker, "TOPRIGHT", CLIP_RIGHT, 0);
	viewport:SetHeight(math.max(GetEditModeTrackerHeight(), 1));
	if firstModule then
		firstModule:SetPoint("TOP", scrollChild, "TOP", 0, -topPadding);
		tracker.NineSlice:SetPoint("BOTTOM", viewport, "BOTTOM", 0, 0);
	end
	restorePending = true;
	-- In case Blizzard has nothing to lay out again.
	C_Timer.After(0.2, FinishDeactivate);

	tracker:SetClampRectInsets(0, 0, 0, 0);

	if tracker:IsInDefaultPosition() then
		anchorConverted = false;
		-- Same height Blizzard's UpdateHeight() uses in the default position.
		local space = GetDefaultPositionSpace();
		if space then
			tracker:SetHeight(space);
		end
	else
		RestoreSavedAnchor();
		-- Same height Blizzard's ObjectiveTrackerContainerMixin:UpdateHeight() uses for a moved tracker.
		tracker:SetHeight(math.max(tracker.editModeHeight or BLIZZARD_DEFAULT_HEIGHT, GetMustFitHeight()));
	end

	if ns.UpdateSelection then
		ns.UpdateSelection();
	end
end

local function Activate()
	if active then
		return;
	end
	CreateFrames();
	active = true;
	restorePending = false;
	viewport:Show();
end

-- Runs after every tracker layout pass (and whenever settings change).
local function RunLayout()
	if not tracker then
		return;
	end

	if not ShouldBeActive() then
		if active then
			Deactivate();
		else
			FinishDeactivate();
		end
		return;
	end

	Activate();
	ReparentModules(scrollChild);

	local topPadding = tracker.topModulePadding or 0;
	local firstModule, lastModule, stackHeight, truncated = GetModuleStack();
	local contentHeight = lastModule and (stackHeight + (tracker.bottomModulePadding or 10)) or 0;

	local maxViewHeight = math.max(GetMaxHeight() - topPadding, 20);
	local viewHeight = 0;
	if lastModule and not tracker:IsCollapsed() then
		viewHeight = math.min(contentHeight, maxViewHeight);
	end

	-- Viewport sits directly under the tracker header.
	viewport:ClearAllPoints();
	viewport:SetPoint("TOPLEFT", tracker, "TOPLEFT", -CLIP_LEFT, -topPadding);
	viewport:SetPoint("TOPRIGHT", tracker, "TOPRIGHT", CLIP_RIGHT, -topPadding);
	viewport:SetHeight(math.max(viewHeight, 1));
	scrollChild:SetSize(tracker:GetWidth() + CLIP_LEFT + CLIP_RIGHT, math.max(contentHeight, 1));

	-- The first module is anchored to the scroll child instead of the tracker; the rest are chained
	-- below it by Blizzard's layout, so they follow along.
	if firstModule then
		firstModule:SetPoint("TOP", scrollChild, "TOP", 0, 0);
	end

	-- Background ends at the bottom of the visible area rather than the bottom of the content.
	if lastModule then
		tracker.NineSlice:SetPoint("BOTTOM", viewport, "BOTTOM", 0, 0);
	end

	scrollRange = math.max(0, contentHeight - viewHeight);
	if scrollRange < 0.5 then
		scrollRange = 0;
	end
	if viewport:GetVerticalScroll() > scrollRange then
		viewport:SetVerticalScroll(scrollRange);
	end

	canScroll = scrollRange > 0;
	viewport:EnableMouseWheel(canScroll);
	scrollBar:SetShown(canScroll and (viewHeight - SCROLLBAR_BOTTOM_INSET) >= SCROLLBAR_MIN_VIEW_HEIGHT);
	SyncScrollBar(viewHeight, contentHeight);
	UpdateFader();

	if not holding then
		EnsureTopAnchor();
	end

	lastTargetHeight = ComputeTargetHeight(topPadding, contentHeight, truncated);
	ApplyTrackerHeight(lastTargetHeight);
end

-- ***********************************************************************************************
-- Hooks
-- ***********************************************************************************************

-- Other files (Skin.lua) run after every layout pass too; they register here so there's a single
-- hook on Blizzard's tracker.
local layoutCallbacks = {};
function ns.RegisterLayoutCallback(callback)
	table.insert(layoutCallbacks, callback);
end

-- Called at the end of every tracker layout pass, including the deferred "dirty" updates. The hooked
-- method is chosen in Compat.lua.
local inLayoutHook = false;
local function OnTrackerUpdated()
	if inLayoutHook then
		return;
	end
	inLayoutHook = true;
	-- pcall so an error can't leave the guard stuck on; the error is still reported normally.
	local ok, err = pcall(function()
		RunLayout();
		for _, callback in ipairs(layoutCallbacks) do
			callback();
		end
	end);
	inLayoutHook = false;
	if not ok then
		geterrorhandler()(err);
	end
end

-- Blizzard's UpdateHeight() just set the height it wants; put ours back.
local function OnTrackerHeightUpdated()
	if ShouldBeActive() then
		if active and lastTargetHeight and holding then
			lastTargetHeight = GetEditModeTrackerHeight();
			ApplyTrackerHeight(lastTargetHeight);
		else
			-- Also redraws the skin and the Edit Mode selection for a new Height setting.
			OnTrackerUpdated();
		end
	elseif active then
		Deactivate();
	end
end

local function OnEditModeEnter()
	if not active then
		return;
	end
	viewport:SetVerticalScroll(0);
	RunLayout();
end

local function OnEditModeExit()
	holding = false;
	RunLayout();
end

-- Mouse down on the tracker's Edit Mode selection, before any drag starts: give the tracker
-- Blizzard's own size and saved anchor, so the position Edit Mode saves on drop is the same as
-- without this addon. Mouse up (or the end of the drag) puts ours back.
local function OnSelectionMouseDown()
	if not active or holding then
		return;
	end
	holding = true;
	if not tracker:IsInDefaultPosition() then
		RestoreSavedAnchor();
	end
	lastTargetHeight = GetEditModeTrackerHeight();
	ApplyTrackerHeight(lastTargetHeight);
end

local function OnSelectionReleased()
	if not holding then
		return;
	end
	holding = false;
	anchorConverted = false;
	RunLayout();
end

-- Runs RunLayout once on the next frame, however many times it's asked for before then.
local layoutQueued = false;
local function RunQueuedLayout()
	layoutQueued = false;
	RunLayout();
end

local function QueueLayout()
	if not layoutQueued then
		layoutQueued = true;
		C_Timer.After(0, RunQueuedLayout);
	end
end

-- Edit Mode re-anchored the tracker from its saved layout: switching layouts (from the Edit Mode
-- window or from another addon), resetting the position, or any other layout change. That replaces
-- our top pin with the layout's own anchor while the frame is still at our height, which shifts the
-- visible part. Forget the pin and redo the layout once Edit Mode has also applied the layout's
-- settings (e.g. height), which happens later in the same update.
local function OnSystemAnchorApplied()
	anchorConverted = false;
	QueueLayout();
end

-- The UI scale or screen size changed (some layout addons change both along with the layout).
-- Put the saved anchor back and pin it again for the new size.
local function OnDisplayChanged()
	if not holding then
		RestoreSavedAnchor();
	end
	QueueLayout();
end

-- How far the scroll bar reaches past the tracker's right edge (Skin.lua sizes the Edit Mode
-- selection to include it). Nil until the scroll bar exists.
-- The height Blizzard gives the tracker (its Height setting, or the default position's space, but
-- at least what must fit). Skin.lua sizes the Edit Mode selection to it.
function ns.GetTrackerLayoutHeight()
	return GetEditModeTrackerHeight();
end

function ns.IsActive()
	return active;
end

function ns.GetScrollBarReach()
	if not scrollBar then
		return nil;
	end
	return SCROLLBAR_OFFSET_X + scrollBar:GetWidth();
end

function ns.OnSettingsChanged()
	RunLayout();
	if ns.ApplySkin then
		ns.ApplySkin();
	end
	if active then
		UpdateFader();
	end
end

local function InitTracker()
	tracker = ObjectiveTrackerFrame;
	hooksecurefunc(tracker, ns.GetLayoutHookMethod(tracker), OnTrackerUpdated);
	hooksecurefunc(tracker, "UpdateHeight", OnTrackerHeightUpdated);
	if tracker.ApplySystemAnchor then
		hooksecurefunc(tracker, "ApplySystemAnchor", OnSystemAnchorApplied);
	end
	EventRegistry:RegisterCallback("EditMode.Enter", OnEditModeEnter, ns);
	EventRegistry:RegisterCallback("EditMode.Exit", OnEditModeExit, ns);
	if tracker.Selection then
		tracker.Selection:HookScript("OnMouseDown", OnSelectionMouseDown);
		tracker.Selection:HookScript("OnMouseUp", OnSelectionReleased);
		tracker.Selection:HookScript("OnDragStop", OnSelectionReleased);
	end

	local displayWatcher = CreateFrame("Frame");
	displayWatcher:RegisterEvent("UI_SCALE_CHANGED");
	displayWatcher:RegisterEvent("DISPLAY_SIZE_CHANGED");
	displayWatcher:SetScript("OnEvent", OnDisplayChanged);

	if ns.InitSkin then
		ns.InitSkin(tracker);
	end
	ns.trackerReady = true;
end

-- ***********************************************************************************************
-- Loading
-- ***********************************************************************************************

local function InitDB()
	ScrollableQuestTrackerDB = ScrollableQuestTrackerDB or {};
	db = ScrollableQuestTrackerDB;

	-- 0.5.x and earlier saved a "Caith Style" checkbox; it became the Dark style.
	if db.skinStyle == nil and db.skinEnabled ~= nil then
		db.skinStyle = db.skinEnabled and ns.STYLE_DARK or ns.STYLE_BLIZZARD;
	end
	db.skinEnabled = nil;
	if db.skinStyle ~= nil and not tContains(ns.STYLES, db.skinStyle) then
		db.skinStyle = nil;
	end

	for key, value in pairs(ns.DEFAULTS) do
		if db[key] == nil then
			db[key] = value;
		end
	end
	-- 0.6.x and earlier had their own Max Height; Blizzard's Height setting replaces it.
	db.maxHeight = nil;
	db.backgroundOpacity = Clamp(db.backgroundOpacity, 0, 100);
	ns.db = db;
end

local loader = CreateFrame("Frame");
loader:RegisterEvent("ADDON_LOADED");
loader:SetScript("OnEvent", function(self, _event, addonName)
	if addonName == ADDON_NAME then
		InitDB();
	end

	if not db then
		return;
	end

	if not ns.trackerReady and ObjectiveTrackerFrame then
		InitTracker();
	end

	if not ns.editModeReady and EditModeSystemSettingsDialog and ns.InitEditModeSettings then
		ns.InitEditModeSettings();
	end

	if ns.trackerReady and ns.editModeReady then
		self:UnregisterEvent("ADDON_LOADED");
	end
end);
