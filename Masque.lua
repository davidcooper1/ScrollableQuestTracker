--[[
	Scrollable Quest Tracker - Masque integration (optional)

	Used by the "Masque" display style. Masque is a button skinning engine: its skins describe how
	to draw around a square action button, not a frame. To borrow the skin's look for the tracker,
	this file:

	  1. Registers a Masque group ("Scrollable Quest Tracker" > "Tracker Border"), so the skin is
	     chosen in Masque's own options like any other group. The group holds no buttons.
	  2. Reads the chosen skin's button frame (its "Normal" layer, or "Border" if a skin hides
	     Normal), with its texture or atlas, texture coordinates, colour and size.
	  3. Hands that to Skin.lua, which cuts it into nine pieces (four corners, four stretchable
	     edges, no centre) and draws it around the tracker.

	Where to cut is worked out from where the button's edge sits in each layer (see
	GetCornerFraction). Skins that hide both layers (such as Dream or Zoomed) have no border to
	borrow; Skin.lua then uses the Dark border instead.

	Masque 12.1.8 was checked in both WoW Forever and retail; the files used here are identical.
	Masque is optional: without it, the Masque style isn't available and nothing here runs.
]]

local _, ns = ...;

local GROUP_ADDON = "Scrollable Quest Tracker";
local GROUP_NAME = "Tracker Border";
local GROUP_STATIC_ID = "TrackerBorder";

-- Masque skins are designed around a 36x36 button. A layer wider than that hangs over the
-- button's edges by half the difference on each side.
local BUTTON_SIZE = 36;

-- Where to cut each layer into corners and edges. Skins place their frame art around the
-- button's edge, which sits (width - 36) / 2 units in from the texture's edge, and the art's curve
-- runs a little way inside the button. So each corner covers the part outside the button plus a
-- quarter of the button inside it. (A fixed share of the texture doesn't work: Blizzard's
-- UI-Quickslot2, used by the Classic skins, has its frame 12-50 px into a 64 px texture, so a 25%
-- cut runs through its right and bottom curves and stretches them.)
local CORNER_INSIDE_BUTTON = BUTTON_SIZE * 0.25;
local MAX_CORNER_FRACTION = 0.45;

local function GetCornerFraction(size, overhang)
	return Clamp((overhang + CORNER_INSIDE_BUTTON) / size, 0.05, MAX_CORNER_FRACTION);
end

local Masque;
local group;
local onChange;

local function GetMasque()
	if Masque == nil then
		Masque = (LibStub and LibStub("Masque", true)) or false;
	end
	return Masque or nil;
end

-- True when Masque is loaded, so the Masque style can be offered.
function ns.IsMasqueAvailable()
	return GetMasque() ~= nil;
end

-- Called by Skin.lua; run when the group's skin or options change in Masque.
function ns.SetMasqueChangedCallback(callback)
	onChange = callback;
end

local function OnGroupChanged()
	if onChange then
		onChange();
	end
end

-- Creates the Masque group. Safe to call more than once; does nothing without Masque.
function ns.InitMasque()
	if group then
		return true;
	end

	local masque = GetMasque();
	if not masque then
		return false;
	end

	group = masque:Group(GROUP_ADDON, GROUP_NAME, GROUP_STATIC_ID);
	if group and group.RegisterCallback then
		group:RegisterCallback(OnGroupChanged);
	end
	return group ~= nil;
end

local function IsUsableLayer(layer)
	return type(layer) == "table" and not layer.Hide and (layer.Texture or layer.Atlas) ~= nil;
end

-- Resolves a layer's texture (or atlas) to a file and texture coordinates.
local function ResolveTexture(layer)
	if layer.Atlas then
		local info = C_Texture and C_Texture.GetAtlasInfo(layer.Atlas);
		if not info then
			return nil;
		end
		return info.file or info.filename, info.leftTexCoord, info.rightTexCoord, info.topTexCoord, info.bottomTexCoord;
	end

	local coords = layer.TexCoords;
	return layer.Texture,
		(coords and coords[1]) or 0, (coords and coords[2]) or 1,
		(coords and coords[3]) or 0, (coords and coords[4]) or 1;
end

-- The skin's icon shape (its Mask), used to shape the background under a curved border.
-- Masks are white shapes on transparent; drawn as a tinted texture they give a filled shape.
local function GetMask(skin)
	local mask = skin.Mask;
	if type(mask) == "string" then
		mask = { Texture = mask };
	end
	if not IsUsableLayer(mask) then
		return nil;
	end

	local file, left, right, top, bottom = ResolveTexture(mask);
	if not file then
		return nil;
	end

	local width = mask.Width or BUTTON_SIZE;
	local height = mask.Height or BUTTON_SIZE;
	return {
		file = file,
		left = left, right = right, top = top, bottom = bottom,
		width = width, height = height,
		-- A mask smaller than the button sits inside the button's edges by half the difference.
		overhangX = (width - BUTTON_SIZE) / 2,
		overhangY = (height - BUTTON_SIZE) / 2,
		cornerFractionX = GetCornerFraction(width, (width - BUTTON_SIZE) / 2),
		cornerFractionY = GetCornerFraction(height, (height - BUTTON_SIZE) / 2),
		offsetX = mask.OffsetX or 0,
		offsetY = mask.OffsetY or 0,
	};
end

-- Returns a description of the border to draw, or nil if the Masque style can't be shown (Masque
-- missing, the group disabled in Masque, or a skin with no frame layer):
--   { file, left, right, top, bottom, width, height, overhangX, overhangY,
--     cornerFractionX, cornerFractionY, offsetX, offsetY, r, g, b, a, blendMode, mask }
-- cornerFractionX/Y: share of the texture (each side) used for the corners; see GetCornerFraction.
-- offsetX/offsetY are the skin's own offset for the frame (some skins' art isn't centred, e.g.
-- Blizzard Modern). mask is the skin's icon shape (see GetMask), or nil for no mask.
function ns.GetMasqueBorder()
	local masque = GetMasque();
	if not (masque and group and group.db) or group.db.Disabled then
		return nil;
	end

	local skin = masque:GetSkin(group.db.SkinID);
	if not skin then
		local _, defaultSkin = masque:GetDefaultSkin();
		skin = defaultSkin;
	end
	if not skin then
		return nil;
	end

	local layerName = "Normal";
	local layer = skin.Normal;
	if not IsUsableLayer(layer) then
		layerName = "Border";
		layer = skin.Border;
	end
	if not IsUsableLayer(layer) then
		return nil;
	end

	local file, left, right, top, bottom = ResolveTexture(layer);
	if not file then
		return nil;
	end

	-- Colour: the group's override for Normal if the player set one in Masque, else the skin's.
	local r, g, b, a = 1, 1, 1, 1;
	if layerName == "Normal" and group.GetColor then
		r, g, b, a = group:GetColor("Normal");
	elseif type(layer.Color) == "table" then
		r, g, b, a = layer.Color[1] or 1, layer.Color[2] or 1, layer.Color[3] or 1, layer.Color[4] or 1;
	end

	local width = layer.Width or BUTTON_SIZE;
	local height = layer.Height or BUTTON_SIZE;

	return {
		file = file,
		left = left, right = right, top = top, bottom = bottom,
		width = width, height = height,
		overhangX = (width - BUTTON_SIZE) / 2,
		overhangY = (height - BUTTON_SIZE) / 2,
		cornerFractionX = GetCornerFraction(width, (width - BUTTON_SIZE) / 2),
		cornerFractionY = GetCornerFraction(height, (height - BUTTON_SIZE) / 2),
		offsetX = layer.OffsetX or 0,
		offsetY = layer.OffsetY or 0,
		r = r or 1, g = g or 1, b = b or 1, a = a or 1,
		blendMode = layer.BlendMode or "BLEND",
		mask = GetMask(skin),
	};
end
