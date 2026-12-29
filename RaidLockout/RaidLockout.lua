--[[--------------------------------------------------------------------------
	RaidLockout - Clear Active (Locked) vs Expired vs Available Raid Tracker
	WotLK 3.3.5a (Interface 30300, Lua 5.1) • Council of Nerds
--------------------------------------------------------------------------]]

local ADDON_NAME = "RaidLockout"
local RL = {}
_G.RaidLockout = RL

local floor, max, min = math.floor, math.max, math.min
local format, lower, find = string.format, string.lower, string.find
local tinsert, tsort = table.insert, table.sort

local function PickHUDFont()
	if _G.ElvUI then
		local E = _G.ElvUI[1]
		if E and E.media and E.media.normFont then return E.media.normFont end
	end
	local probe = UIParent:CreateFontString(nil, "OVERLAY")
	if probe:SetFont("Interface\\AddOns\\ElvUI\\Media\\Fonts\\PTSansNarrow.ttf", 11, "") then
		probe:Hide()
		return "Interface\\AddOns\\ElvUI\\Media\\Fonts\\PTSansNarrow.ttf"
	end
	probe:Hide()
	return "Fonts\\ARIALN.TTF"
end

local FONT = PickHUDFont()
local WHITE_TEX = "Interface\\Buttons\\WHITE8X8"
local VISIBLE_ROWS = 10
local ROW_HEIGHT = 25

-- Major WotLK 3.3.5a Raids for the "WotLK Raids" checklist tab
-- ICC & RS share 10 (N/H) and 25 (N/H) lockouts in 3.3.5a; ToC has 4 separate lockouts (10N, 10H, 25N, 25H).
local WOTLK_RAIDS = {
	{ short = "ICC",  name = "Icecrown Citadel",      match = "icecrown citadel",      modes = { { sz = 10, label = "10 N/H" }, { sz = 25, label = "25 N/H" } } },
	{ short = "RS",   name = "The Ruby Sanctum",      match = "ruby sanctum",          modes = { { sz = 10, label = "10 N/H" }, { sz = 25, label = "25 N/H" } } },
	{ short = "ToC",  name = "Trial of the Crusader", match = "trial of the crusader", modes = { { sz = 10, heroic = false, label = "10 NM" }, { sz = 10, heroic = true, label = "10 HC" }, { sz = 25, heroic = false, label = "25 NM" }, { sz = 25, heroic = true, label = "25 HC" } } },
	{ short = "VoA",  name = "Vault of Archavon",     match = "vault of archavon",     modes = { { sz = 10, label = "10 NM" }, { sz = 25, label = "25 NM" } } },
	{ short = "Ony",  name = "Onyxia's Lair",         match = "onyxia",                modes = { { sz = 10, label = "10 NM" }, { sz = 25, label = "25 NM" } } },
	{ short = "Uld",  name = "Ulduar",                match = "ulduar",                modes = { { sz = 10, label = "10 NM" }, { sz = 25, label = "25 NM" } } },
	{ short = "Naxx", name = "Naxxramas",             match = "naxxramas",             modes = { { sz = 10, label = "10 NM" }, { sz = 25, label = "25 NM" } } },
	{ short = "OS",   name = "The Obsidian Sanctum",  match = "obsidian sanctum",      modes = { { sz = 10, label = "10 NM" }, { sz = 25, label = "25 NM" } } },
	{ short = "EoE",  name = "The Eye of Eternity",   match = "eye of eternity",       modes = { { sz = 10, label = "10 NM" }, { sz = 25, label = "25 NM" } } },
}

local function GetShortRaidName(fullName)
	if not fullName then return nil end
	local low = lower(fullName)
	for _, def in ipairs(WOTLK_RAIDS) do
		if find(low, def.match, 1, true) then
			return def.short
		end
	end
	if find(low, "forge of souls", 1, true) then return "FoS" end
	if find(low, "pit of saron", 1, true) then return "PoS" end
	if find(low, "halls of reflection", 1, true) then return "HoR" end
	if find(low, "trial of the champion", 1, true) then return "ToC5" end
	if find(low, "karazhan", 1, true) then return "Kara" end
	if find(low, "black temple", 1, true) then return "BT" end
	if find(low, "sunwell", 1, true) then return "SWP" end
	return nil
end

local function FormatRaidDisplayName(fullName, shortOverride)
	local tag = shortOverride or GetShortRaidName(fullName)
	if tag then
		return format("|cff00e5ff[%s]|r %s", tag, fullName)
	end
	return fullName
end

RL.instances = {}        -- current character's live saved instances
RL.activeTab = "ALL"     -- "ALL", "LOCKED", "EXPIRED", "CHECKLIST"
RL.showHeroics = false   -- false = raids only, true = include 5-man heroics
RL.scrollOffset = 0
RL.lastRequestAt = 0
RL._updatingScroll = false

-- Helpers -----------------------------------------------------------

local function PrintMsg(text)
	DEFAULT_CHAT_FRAME:AddMessage("|cff00e5ff[RaidLockout]|r " .. tostring(text))
end

local function GetClassRGB()
	local _, cf = UnitClass("player")
	if cf == "PRIEST" then
		if GetTalentTabInfo then
			local _, _, p1 = GetTalentTabInfo(1)
			local _, _, p2 = GetTalentTabInfo(2)
			local _, _, p3 = GetTalentTabInfo(3)
			if (p3 or 0) > (p1 or 0) and (p3 or 0) > (p2 or 0) then
				return 0.68, 0.42, 0.98
			end
		end
		return 0.96, 0.76, 0.26
	end
	local c = cf and RAID_CLASS_COLORS and RAID_CLASS_COLORS[cf]
	if c then return c.r, c.g, c.b end
	return 0.28, 0.74, 0.98
end

local function ApplyBox(frame, bgAlpha)
	frame:SetBackdrop({
		bgFile = WHITE_TEX,
		edgeFile = WHITE_TEX,
		tile = false,
		edgeSize = 1,
		insets = { left = 0, right = 0, top = 0, bottom = 0 },
	})
	frame:SetBackdropColor(0.047, 0.047, 0.059, bgAlpha or 0.96)
	frame:SetBackdropBorderColor(0.155, 0.160, 0.195, 1)
end

local function FormatResetTime(sec)
	if not sec or sec <= 0 then
		return "Expired"
	end
	local days = floor(sec / 86400)
	local hours = floor((sec % 86400) / 3600)
	local mins = floor((sec % 3600) / 60)
	if days > 0 then
		return format("%dd %dh", days, hours)
	elseif hours > 0 then
		return format("%dh %dm", hours, mins)
	elseif mins > 0 then
		return format("%dm", mins)
	else
		return "<1m"
	end
end

local function FormatDiffTag(isRaid, maxPlayers, difficulty, difficultyName)
	if not isRaid then
		if difficulty == 2 or (difficultyName and find(lower(difficultyName), "heroic")) then
			return "5 HC"
		end
		return "5 NM"
	end
	local size = maxPlayers or 0
	if size == 0 then
		if difficulty == 1 or difficulty == 3 then size = 10
		elseif difficulty == 2 or difficulty == 4 then size = 25
		end
	end
	local isHeroic = (difficulty == 3 or difficulty == 4)
	if not isHeroic and difficultyName and find(lower(difficultyName), "heroic") then
		isHeroic = true
	end
	if size > 0 then
		return tostring(size) .. (isHeroic and " HC" or " NM")
	end
	return difficultyName or "Raid"
end

local function GetCharKey()
	local name = UnitName("player") or "Unknown"
	local realm = GetRealmName() or "Realm"
	return name .. " - " .. realm
end

local function SetHUDFont(fs, size)
	fs:SetFont(FONT, size, "")
	fs:SetShadowOffset(1, -1)
	fs:SetShadowColor(0, 0, 0, 0.85)
end

local function SetBtnActive(btn, active, accentR, accentG, accentB)
	btn.activeHighlight = active
	local r, g, b = accentR or 0.96, accentG or 0.76, accentB or 0.26
	if active then
		if btn._fill then btn._fill:SetVertexColor(r, g, b, 0.22) end
		if btn._ul then btn._ul:SetVertexColor(r, g, b, 1.0); btn._ul:Show() end
		btn.label:SetTextColor(1, 1, 1)
	else
		if btn._fill then btn._fill:SetVertexColor(1, 1, 1, btn._isTab and 0.02 or 0.055) end
		if btn._ul then btn._ul:Hide() end
		btn.label:SetTextColor(0.76, 0.80, 0.87)
	end
end

local function CreateMiniButton(parent, width, height, text)
	local btn = CreateFrame("Button", nil, parent)
	btn:SetSize(width, height)

	local fill = btn:CreateTexture(nil, "BACKGROUND")
	fill:SetAllPoints(btn)
	fill:SetTexture(WHITE_TEX)
	fill:SetVertexColor(1, 1, 1, 0.04)
	btn._fill = fill

	local ul = btn:CreateTexture(nil, "OVERLAY")
	ul:SetHeight(2)
	ul:SetPoint("BOTTOMLEFT", 2, 0)
	ul:SetPoint("BOTTOMRIGHT", -2, 0)
	ul:SetTexture(WHITE_TEX)
	ul:Hide()
	btn._ul = ul

	local fs = btn:CreateFontString(nil, "OVERLAY")
	SetHUDFont(fs, 10.5)
	fs:SetPoint("CENTER", btn, "CENTER", 0, 0)
	fs:SetText(text or "")
	fs:SetTextColor(0.76, 0.79, 0.85)
	btn.label = fs

	btn:SetScript("OnEnter", function(self)
		if not self.activeHighlight then
			self._fill:SetVertexColor(1, 1, 1, 0.10)
			self.label:SetTextColor(1, 1, 1)
		end
	end)
	btn:SetScript("OnLeave", function(self)
		SetBtnActive(self, self.activeHighlight == true, self.ar, self.ag, self.ab)
	end)
	return btn
end

-- Data Scanning -----------------------------------------------------

function RL:RequestUpdate(force)
	local now = GetTime()
	if not force and (now - self.lastRequestAt) < 1.5 then return end
	self.lastRequestAt = now
	if RequestRaidInfo then
		RequestRaidInfo()
	end
end

function RL:ScanInstances()
	local list = {}
	local nowUnix = time()
	local num = GetNumSavedInstances and GetNumSavedInstances() or 0

	for i = 1, num do
		local name, id, reset, difficulty, locked, extended, _, isRaid, maxPlayers, difficultyName = GetSavedInstanceInfo(i)
		if name then
			local rem = (reset and reset > 0) and reset or 0
			local isActive = (locked == true or locked == 1) and (rem > 0)
			local isExt = (extended == true or extended == 1)
			local raidFlag = (isRaid == true or isRaid == 1)
			local diffTag = FormatDiffTag(raidFlag, maxPlayers, difficulty, difficultyName)

			list[#list + 1] = {
				index = i,
				name = name,
				id = id or 0,
				reset = rem,
				expiresAt = rem > 0 and (nowUnix + rem) or 0,
				difficulty = difficulty or 0,
				difficultyName = difficultyName or "",
				diffTag = diffTag,
				locked = isActive,
				extended = isExt,
				isRaid = raidFlag,
				maxPlayers = maxPlayers or (raidFlag and 10 or 5),
			}
		end
	end

	-- Sort: Active (Locked) first, then Expired; within each group, Raids before Heroics, then name
	tsort(list, function(a, b)
		if a.locked ~= b.locked then return a.locked end
		if a.isRaid ~= b.isRaid then return a.isRaid end
		if a.name ~= b.name then return a.name < b.name end
		return (a.maxPlayers or 0) < (b.maxPlayers or 0)
	end)

	self.instances = list

	-- Persist snapshot for alt tooltip inspection
	if RaidLockoutDB then
		RaidLockoutDB.chars = RaidLockoutDB.chars or {}
		local _, classFile = UnitClass("player")
		local saved = {}
		for _, inst in ipairs(list) do
			if inst.isRaid and inst.locked then
				saved[#saved + 1] = {
					name = inst.name,
					diffTag = inst.diffTag,
					expiresAt = inst.expiresAt,
					extended = inst.extended,
				}
			end
		end
		RaidLockoutDB.chars[GetCharKey()] = {
			class = classFile or "WARRIOR",
			updated = nowUnix,
			raids = saved,
		}
	end

	self:RefreshUI()
end

function RL:GetCounts()
	local lockedRaids, expiredRaids, lockedHeroics = 0, 0, 0
	for _, inst in ipairs(self.instances) do
		if inst.isRaid then
			if inst.locked then
				lockedRaids = lockedRaids + 1
			else
				expiredRaids = expiredRaids + 1
			end
		elseif inst.locked then
			lockedHeroics = lockedHeroics + 1
		end
	end
	return lockedRaids, expiredRaids, lockedHeroics
end

function RL:BuildDisplayRows()
	local out = {}
	local nowUnix = time()

	if self.activeTab == "CHECKLIST" then
		for _, def in ipairs(WOTLK_RAIDS) do
			for _, m in ipairs(def.modes) do
				local matchedActive = nil
				local matchedExpired = nil
				for _, inst in ipairs(self.instances) do
					if inst.isRaid and inst.maxPlayers == m.sz and find(lower(inst.name), def.match, 1, true) then
						local instHeroic = (inst.difficulty == 3 or inst.difficulty == 4)
						local modeOk = (m.heroic == nil) or (m.heroic == instHeroic)
						if modeOk then
							if inst.locked then
								matchedActive = inst
								break
							elseif not matchedExpired then
								matchedExpired = inst
							end
						end
					end
				end

				if matchedActive then
					local rem = max(0, matchedActive.expiresAt - nowUnix)
					out[#out + 1] = {
						kind = "LOCKED",
						title = FormatRaidDisplayName(def.name, def.short),
						rawTitle = def.name,
						diffTag = matchedActive.diffTag,
						statusText = matchedActive.extended and "LOCKED (EXT)" or "LOCKED",
						timeText = FormatResetTime(rem),
						idText = "ID " .. tostring(matchedActive.id),
						inst = matchedActive,
					}
				else
					out[#out + 1] = {
						kind = "OPEN",
						title = FormatRaidDisplayName(def.name, def.short),
						rawTitle = def.name,
						diffTag = m.label,
						statusText = matchedExpired and "OPEN (Expired)" or "OPEN",
						timeText = "Ready to run",
						idText = matchedExpired and ("Old ID " .. tostring(matchedExpired.id)) or "Not saved",
						inst = matchedExpired,
					}
				end
			end
		end
		return out
	end

	-- ALL / LOCKED / EXPIRED views from actual saved instances
	for _, inst in ipairs(self.instances) do
		if inst.isRaid or self.showHeroics then
			local rem = inst.locked and max(0, inst.expiresAt - nowUnix) or 0
			local isStillLocked = inst.locked and rem > 0
			local include = (self.activeTab == "ALL")
				or (self.activeTab == "LOCKED" and isStillLocked)
				or (self.activeTab == "EXPIRED" and not isStillLocked)

			if include then
				out[#out + 1] = {
					kind = isStillLocked and "LOCKED" or "EXPIRED",
					title = FormatRaidDisplayName(inst.name),
					rawTitle = inst.name,
					diffTag = inst.diffTag,
					statusText = isStillLocked and (inst.extended and "LOCKED (EXT)" or "LOCKED") or "EXPIRED",
					timeText = isStillLocked and FormatResetTime(rem) or "Can run again",
					idText = "ID " .. tostring(inst.id),
					inst = inst,
				}
			end
		end
	end

	return out
end

-- UI Construction ---------------------------------------------------

function RL:CreateUI()
	if self.frame then return end

	-- Compact floating toggle pill
	local pill = CreateFrame("Button", "RaidLockoutToggleBtn", UIParent)
	pill:SetSize(96, 22)
	pill:SetPoint("TOPRIGHT", UIParent, "TOPRIGHT", -220, -18)
	pill:SetFrameStrata("MEDIUM")
	pill:SetMovable(true)
	pill:EnableMouse(true)
	pill:RegisterForDrag("LeftButton")
	pill:SetClampedToScreen(true)
	ApplyBox(pill, 0.92)
	pill:SetBackdropBorderColor(0.24, 0.30, 0.38, 1)

	local pLabel = pill:CreateFontString(nil, "OVERLAY")
	SetHUDFont(pLabel, 11)
	pLabel:SetPoint("CENTER", pill, "CENTER", 0, 0)
	pLabel:SetText("|cffe4e4e7Locks|r |cff71717a(0)|r")
	pill.label = pLabel

	pill:SetScript("OnDragStart", pill.StartMoving)
	pill:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local p, _, rp, x, y = self:GetPoint()
		RaidLockoutDB = RaidLockoutDB or {}
		RaidLockoutDB.btnPos = { p, rp, x, y }
	end)
	pill:SetScript("OnClick", function()
		RL:Toggle()
	end)
	pill:SetScript("OnEnter", function(self)
		self:SetBackdropBorderColor(0.35, 0.78, 0.95, 1)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOMLEFT")
		GameTooltip:SetText("|cff00e5ffRaidLockout|r", 1, 1, 1)
		local lR, eR, lH = RL:GetCounts()
		GameTooltip:AddLine(format("Active Raids Locked: |cffff5555%d|r", lR), 0.9, 0.9, 0.9)
		GameTooltip:AddLine(format("Expired Raids (Open): |cff44dd77%d|r", eR), 0.9, 0.9, 0.9)
		if lH > 0 then
			GameTooltip:AddLine(format("Locked 5-man Heroics: |cffffaa44%d|r", lH), 0.9, 0.9, 0.9)
		end

		-- Show alts with active raid lockouts
		if RaidLockoutDB and RaidLockoutDB.chars then
			local curKey = GetCharKey()
			local nowUnix = time()
			local shownHeader = false
			for charKey, data in pairs(RaidLockoutDB.chars) do
				if charKey ~= curKey and data.raids and #data.raids > 0 then
					local activeAlt = {}
					for _, r in ipairs(data.raids) do
						if r.expiresAt and r.expiresAt > nowUnix then
							local sName = GetShortRaidName(r.name) or r.name
							activeAlt[#activeAlt + 1] = format("%s %s (%s)", sName, r.diffTag or "", FormatResetTime(r.expiresAt - nowUnix))
						end
					end
					if #activeAlt > 0 then
						if not shownHeader then
							GameTooltip:AddLine(" ")
							GameTooltip:AddLine("Other Characters (Active):", 0.6, 0.85, 1)
							shownHeader = true
						end
						GameTooltip:AddLine("  " .. charKey .. ": " .. table.concat(activeAlt, ", "), 0.8, 0.82, 0.86, true)
					end
				end
			end
		end

		GameTooltip:AddLine(" ")
		GameTooltip:AddLine("|cff9ca3afLeft-Click:|r Open / Close", 1, 1, 1)
		if self._ndFloatPod or not self._ndDocked then
			GameTooltip:AddLine("|cff9ca3afDrag:|r Move anywhere", 1, 1, 1)
		end
		GameTooltip:Show()
	end)
	pill:SetScript("OnLeave", function(self)
		self:SetBackdropBorderColor(0.24, 0.30, 0.38, 1)
		GameTooltip:Hide()
	end)
	self.toggleBtn = pill

	-- Main Ultra-Minimal Compact HUD Window
	local W, H = 532, 344
	local f = CreateFrame("Frame", "RaidLockoutFrame", UIParent)
	f:SetSize(W, H)
	f:SetPoint("CENTER", UIParent, "CENTER", 0, 30)
	f:SetFrameStrata("HIGH")
	f:SetToplevel(true)
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetClampedToScreen(true)
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local p, _, rp, x, y = self:GetPoint()
		RaidLockoutDB = RaidLockoutDB or {}
		RaidLockoutDB.pos = { p, rp, x, y }
	end)
	ApplyBox(f, 0.97)
	f:SetBackdropColor(0.045, 0.048, 0.062, 0.97)
	f:SetBackdropBorderColor(0.14, 0.15, 0.19, 1)
	f:Hide()
	tinsert(UISpecialFrames, "RaidLockoutFrame")
	self.frame = f

	local cr, cg, cb = GetClassRGB()
	local bgGrad = f:CreateTexture(nil, "BACKGROUND")
	bgGrad:SetPoint("TOPLEFT", 1, -1)
	bgGrad:SetPoint("BOTTOMRIGHT", -1, 1)
	bgGrad:SetTexture(WHITE_TEX)
	bgGrad:SetGradientAlpha("VERTICAL", 0.032, 0.034, 0.046, 0.95, 0.072, 0.076, 0.098, 0.95)

	local topGlow = f:CreateTexture(nil, "BORDER")
	topGlow:SetHeight(36)
	topGlow:SetPoint("TOPLEFT", 1, -1)
	topGlow:SetPoint("TOPRIGHT", -1, -1)
	topGlow:SetTexture(WHITE_TEX)
	topGlow:SetGradientAlpha("VERTICAL", cr, cg, cb, 0.0, cr, cg, cb, 0.14)

	local stripe = f:CreateTexture(nil, "OVERLAY")
	stripe:SetHeight(1)
	stripe:SetPoint("TOPLEFT", 1, -1)
	stripe:SetPoint("TOPRIGHT", -1, -1)
	stripe:SetTexture(WHITE_TEX)
	stripe:SetVertexColor(cr, cg, cb, 0.95)

	-- Only tick countdowns while the window is open
	local tickAccum = 0
	f:SetScript("OnShow", function(self)
		self:Raise()
		tickAccum = 0
		RL:RequestUpdate(true)
		RL:RefreshUI()
	end)
	f:SetScript("OnUpdate", function(_, elapsed)
		tickAccum = tickAccum + elapsed
		if tickAccum < 1.0 then return end
		tickAccum = 0
		RL:RefreshUI()
	end)

	-- Borderless Top Header Row
	local title = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(title, 13.5)
	title:SetPoint("TOPLEFT", 12, -9)
	title:SetText("|cfffafafaRaidLockout|r")

	local summaryFS = f:CreateFontString(nil, "OVERLAY")
	SetHUDFont(summaryFS, 10.5)
	summaryFS:SetPoint("LEFT", title, "RIGHT", 10, 0)
	self.summaryFS = summaryFS

	local closeBtn = CreateFrame("Button", nil, f)
	closeBtn:SetSize(20, 20)
	closeBtn:SetPoint("TOPRIGHT", -7, -6)
	local cBg = closeBtn:CreateTexture(nil, "BACKGROUND")
	cBg:SetAllPoints(closeBtn)
	cBg:SetTexture(WHITE_TEX)
	cBg:SetVertexColor(0.85, 0.22, 0.24, 0)
	local cFS = closeBtn:CreateFontString(nil, "OVERLAY")
	SetHUDFont(cFS, 13)
	cFS:SetPoint("CENTER", 0, 0)
	cFS:SetText("×")
	cFS:SetTextColor(0.55, 0.58, 0.66)
	closeBtn:SetScript("OnEnter", function() cBg:SetVertexColor(0.85, 0.22, 0.24, 0.24); cFS:SetTextColor(1, 0.55, 0.55) end)
	closeBtn:SetScript("OnLeave", function() cBg:SetVertexColor(0.85, 0.22, 0.24, 0); cFS:SetTextColor(0.55, 0.58, 0.66) end)
	closeBtn:SetScript("OnClick", function() f:Hide() end)

	local refBtn = CreateMiniButton(f, 54, 20, "Refresh")
	refBtn:SetPoint("RIGHT", closeBtn, "LEFT", -4, 0)
	refBtn:SetScript("OnClick", function()
		RL:RequestUpdate(true)
		RL:ScanInstances()
	end)

	local hLine = f:CreateTexture(nil, "ARTWORK")
	hLine:SetHeight(1)
	hLine:SetPoint("TOPLEFT", 0, -31)
	hLine:SetPoint("TOPRIGHT", 0, -31)
	hLine:SetTexture(WHITE_TEX)
	hLine:SetVertexColor(1, 1, 1, 0.06)

	-- Clean Borderless Underline Filter Tabs
	local tabs = {
		{ key = "ALL",       label = "All",         w = 42, r = cr,   g = cg,   b = cb },
		{ key = "LOCKED",    label = "Locked",      w = 58, r = 0.95, g = 0.36, b = 0.38 },
		{ key = "EXPIRED",   label = "Open",        w = 52, r = 0.28, g = 0.84, b = 0.48 },
		{ key = "CHECKLIST", label = "WotLK Raids", w = 84, r = 0.96, g = 0.78, b = 0.24 },
	}
	self.tabButtons = {}
	local tx = 10
	for _, tDef in ipairs(tabs) do
		local b = CreateMiniButton(f, tDef.w, 22, tDef.label)
		b._isTab = true
		b._fill:SetVertexColor(1, 1, 1, 0)
		b:SetPoint("TOPLEFT", f, "TOPLEFT", tx, -34)
		b.tabKey = tDef.key
		b.ar, b.ag, b.ab = tDef.r, tDef.g, tDef.b
		b:SetScript("OnClick", function()
			RL.activeTab = tDef.key
			RL.scrollOffset = 0
			RL:UpdateTabStyles()
			RL:RefreshUI()
		end)
		self.tabButtons[#self.tabButtons + 1] = b
		tx = tx + tDef.w + 4
	end

	-- Compact 5-man Heroics Toggle on right
	local hcBtn = CreateMiniButton(f, 88, 20, "5m HC: OFF")
	hcBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -35)
	hcBtn.ar, hcBtn.ag, hcBtn.ab = 0.95, 0.72, 0.24
	hcBtn:SetScript("OnClick", function()
		RL.showHeroics = not RL.showHeroics
		RaidLockoutDB = RaidLockoutDB or {}
		RaidLockoutDB.showHeroics = RL.showHeroics
		RL.scrollOffset = 0
		RL:UpdateHeroicBtn()
		RL:RefreshUI()
	end)
	self.hcBtn = hcBtn

	-- Hairline Column Header (Zero Box!)
	local colBar = CreateFrame("Frame", nil, f)
	colBar:SetSize(W - 20, 18)
	colBar:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -61)
	local colLine = colBar:CreateTexture(nil, "ARTWORK")
	colLine:SetHeight(1)
	colLine:SetPoint("BOTTOMLEFT", 0, 0)
	colLine:SetPoint("BOTTOMRIGHT", 0, 0)
	colLine:SetTexture(WHITE_TEX)
	colLine:SetVertexColor(1, 1, 1, 0.08)

	local COLS = {
		{ x = 8,   label = "RAID / INSTANCE" },
		{ x = 212, label = "MODE" },
		{ x = 262, label = "STATUS" },
		{ x = 358, label = "RESETS" },
		{ x = 448, label = "ACTION" },
	}
	for _, c in ipairs(COLS) do
		local fs = colBar:CreateFontString(nil, "OVERLAY")
		SetHUDFont(fs, 9)
		fs:SetPoint("LEFT", colBar, "LEFT", c.x, 1)
		fs:SetTextColor(0.46, 0.50, 0.58)
		fs:SetText(c.label)
	end

	-- Borderless List Container (directly on gradient HUD canvas!)
	local listBox = CreateFrame("Frame", nil, f)
	listBox:SetSize(W - 20, VISIBLE_ROWS * ROW_HEIGHT + 2)
	listBox:SetPoint("TOPLEFT", colBar, "BOTTOMLEFT", 0, -2)

	local function HandleScroll(_, delta)
		local rowsData = RL:BuildDisplayRows()
		local maxOff = max(0, #rowsData - VISIBLE_ROWS)
		RL.scrollOffset = max(0, min(maxOff, RL.scrollOffset - delta))
		RL:RefreshUI()
	end
	listBox:EnableMouseWheel(true)
	listBox:SetScript("OnMouseWheel", HandleScroll)

	-- Minimal vertical scrollbar
	local sb = CreateFrame("Slider", nil, listBox)
	sb:SetOrientation("VERTICAL")
	sb:SetSize(6, VISIBLE_ROWS * ROW_HEIGHT)
	sb:SetPoint("TOPRIGHT", listBox, "TOPRIGHT", -3, -2)
	sb:SetMinMaxValues(0, 0)
	sb:SetValueStep(1)
	sb:SetValue(0)
	local sbTrack = sb:CreateTexture(nil, "BACKGROUND")
	sbTrack:SetAllPoints(sb)
	sbTrack:SetTexture(WHITE_TEX)
	sbTrack:SetVertexColor(0.11, 0.12, 0.15, 1)
	local sbThumb = sb:CreateTexture(nil, "OVERLAY")
	sbThumb:SetSize(6, 36)
	sbThumb:SetTexture(WHITE_TEX)
	sbThumb:SetVertexColor(0.32, 0.38, 0.46, 1)
	sb:SetThumbTexture(sbThumb)
	sb:SetScript("OnValueChanged", function(_, val)
		if RL._updatingScroll then return end
		local newOff = floor(val + 0.5)
		if newOff ~= RL.scrollOffset then
			RL.scrollOffset = newOff
			RL:RefreshUI()
		end
	end)
	sb:EnableMouseWheel(true)
	sb:SetScript("OnMouseWheel", HandleScroll)
	self.scrollBar = sb

	local emptyFS = listBox:CreateFontString(nil, "OVERLAY")
	emptyFS:SetFont(FONT, 11, "")
	emptyFS:SetPoint("CENTER", listBox, "CENTER", 0, 0)
	emptyFS:SetTextColor(0.50, 0.58, 0.66)
	self.emptyFS = emptyFS

	-- Pooled Row Frames (clean borderless rows directly on HUD canvas)
	self.rows = {}
	for i = 1, VISIBLE_ROWS do
		local row = CreateFrame("Frame", nil, listBox)
		row:SetSize(W - 30, ROW_HEIGHT)
		row:SetPoint("TOPLEFT", listBox, "TOPLEFT", 0, -1 - (i - 1) * ROW_HEIGHT)
		row:EnableMouse(true)
		row:EnableMouseWheel(true)
		row:SetScript("OnMouseWheel", HandleScroll)
		row.even = (i % 2 == 0)

		local bg = row:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints(row)
		bg:SetTexture(WHITE_TEX)
		row.bg = bg

		-- Slim 2px status indicator bar
		local bar = row:CreateTexture(nil, "ARTWORK")
		bar:SetSize(2, ROW_HEIGHT - 4)
		bar:SetPoint("LEFT", row, "LEFT", 0, 0)
		bar:SetTexture(WHITE_TEX)
		row.bar = bar

		local hLine = row:CreateTexture(nil, "BORDER")
		hLine:SetHeight(1)
		hLine:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 0, 0)
		hLine:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", 0, 0)
		hLine:SetTexture(WHITE_TEX)
		hLine:SetVertexColor(1, 1, 1, 0.04)

		local nameFS = row:CreateFontString(nil, "OVERLAY")
		SetHUDFont(nameFS, 11)
		nameFS:SetPoint("LEFT", row, "LEFT", 8, 0)
		nameFS:SetWidth(200)
		nameFS:SetJustifyH("LEFT")
		if nameFS.SetWordWrap then nameFS:SetWordWrap(false) end
		row.nameFS = nameFS

		local diffFS = row:CreateFontString(nil, "OVERLAY")
		SetHUDFont(diffFS, 10.5)
		diffFS:SetPoint("LEFT", row, "LEFT", 212, 0)
		diffFS:SetWidth(46)
		diffFS:SetJustifyH("LEFT")
		row.diffFS = diffFS

		local statusFS = row:CreateFontString(nil, "OVERLAY")
		SetHUDFont(statusFS, 10.5)
		statusFS:SetPoint("LEFT", row, "LEFT", 262, 0)
		statusFS:SetWidth(92)
		statusFS:SetJustifyH("LEFT")
		row.statusFS = statusFS

		local timeFS = row:CreateFontString(nil, "OVERLAY")
		SetHUDFont(timeFS, 10.5)
		timeFS:SetPoint("LEFT", row, "LEFT", 358, 0)
		timeFS:SetWidth(84)
		timeFS:SetJustifyH("LEFT")
		row.timeFS = timeFS

		local extBtn = CreateMiniButton(row, 54, 18, "Extend")
		extBtn:SetPoint("RIGHT", row, "RIGHT", -2, 0)
		extBtn:EnableMouseWheel(true)
		extBtn:SetScript("OnMouseWheel", HandleScroll)
		extBtn:SetScript("OnClick", function()
			local d = row.data
			if d and d.inst and d.inst.index and SetSavedInstanceExtend then
				SetSavedInstanceExtend(d.inst.index, not d.inst.extended)
				RL:RequestUpdate(true)
				RL:ScanInstances()
			end
		end)
		row.extBtn = extBtn

		row:SetScript("OnEnter", function(self)
			self.bg:SetVertexColor(1, 1, 1, 0.08)
			local d = self.data
			if d then
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
				GameTooltip:SetText(d.title .. " (" .. d.diffTag .. ")", 1, 1, 1)
				if d.kind == "LOCKED" then
					GameTooltip:AddLine("Status: ACTIVE LOCKOUT", 0.98, 0.44, 0.44)
					GameTooltip:AddLine("Resets in: " .. d.timeText, 0.98, 0.80, 0.25)
					if d.inst and d.inst.id and d.inst.id > 0 then
						GameTooltip:AddLine("ID: " .. tostring(d.inst.id), 0.65, 0.68, 0.74)
					end
				elseif d.kind == "EXPIRED" then
					GameTooltip:AddLine("Status: EXPIRED (Open to run)", 0.30, 0.88, 0.50)
				else
					GameTooltip:AddLine("Status: OPEN (Available this week)", 0.30, 0.88, 0.50)
				end
				GameTooltip:Show()
			end
		end)
		row:SetScript("OnLeave", function(self)
			RL:ApplyRowColors(self)
			GameTooltip:Hide()
		end)

		row:Hide()
		self.rows[i] = row
	end

	self:UpdateTabStyles()
	self:UpdateHeroicBtn()
end

function RL:UpdateTabStyles()
	if not self.tabButtons then return end
	for _, b in ipairs(self.tabButtons) do
		SetBtnActive(b, b.tabKey == self.activeTab, b.ar, b.ag, b.ab)
	end
end

function RL:UpdateHeroicBtn()
	if not self.hcBtn then return end
	self.hcBtn.label:SetText(self.showHeroics and "5m HC: |cff4ade80ON|r" or "5m HC: |cff71717aOFF|r")
	SetBtnActive(self.hcBtn, self.showHeroics, 0.28, 0.84, 0.48)
end

function RL:ApplyRowColors(row)
	local d = row and row.data
	if not d then return end
	if d.kind == "LOCKED" then
		row.bg:SetVertexColor(0.95, 0.24, 0.26, 0.11)
		row.bar:SetVertexColor(0.96, 0.34, 0.36, 0.95)
	elseif d.kind == "EXPIRED" or d.kind == "OPEN" then
		row.bg:SetVertexColor(0.22, 0.84, 0.46, 0.08)
		row.bar:SetVertexColor(0.28, 0.84, 0.48, 0.90)
	elseif row.even then
		row.bg:SetVertexColor(1, 1, 1, 0.025)
		row.bar:SetVertexColor(0.30, 0.34, 0.42, 0.45)
	else
		row.bg:SetVertexColor(0, 0, 0, 0)
		row.bar:SetVertexColor(0.30, 0.34, 0.42, 0.45)
	end
end

function RL:RefreshUI()
	local lockedRaids, expiredRaids, lockedHeroics = self:GetCounts()

	if self.toggleBtn then
		if self.toggleBtn._ndDocked then
			if lockedRaids > 0 then
				self.toggleBtn.label:SetText(format("|cfff87171%d|r", lockedRaids))
			else
				self.toggleBtn.label:SetText("|cff4ade800|r")
			end
		elseif lockedRaids > 0 then
			self.toggleBtn.label:SetText(format("|cffe4e4e7Locks|r |cfff87171(%d)|r", lockedRaids))
		else
			self.toggleBtn.label:SetText("|cffe4e4e7Locks|r |cff4ade80(0)|r")
		end
	end

	if not self.frame or not self.frame:IsShown() then return end

	if self.summaryFS then
		self.summaryFS:SetText(format("|cffff5555Locked: %d|r  |cff556677•|r  |cff44dd77Expired: %d|r", lockedRaids, expiredRaids))
	end

	local rowsData = self:BuildDisplayRows()
	local total = #rowsData
	local maxOff = max(0, total - VISIBLE_ROWS)
	if self.scrollOffset > maxOff then self.scrollOffset = maxOff end

	if self.scrollBar then
		self._updatingScroll = true
		self.scrollBar:SetMinMaxValues(0, maxOff)
		self.scrollBar:SetValue(self.scrollOffset)
		self._updatingScroll = false
		if maxOff > 0 then self.scrollBar:Show() else self.scrollBar:Hide() end
	end

	if total == 0 then
		if self.activeTab == "LOCKED" then
			self.emptyFS:SetText("|cff44dd77No active raid lockouts! All raids are open.|r")
		elseif self.activeTab == "EXPIRED" then
			self.emptyFS:SetText("No expired lockouts in your list.")
		else
			self.emptyFS:SetText("|cff44dd77No saved raids yet — check the 'WotLK Raids' tab!|r")
		end
		self.emptyFS:Show()
	else
		self.emptyFS:Hide()
	end

	for i = 1, VISIBLE_ROWS do
		local row = self.rows[i]
		local d = rowsData[i + self.scrollOffset]
		row.data = d
		if d then
			row.nameFS:SetText(d.title)
			row.diffFS:SetText(d.diffTag)
			row.statusFS:SetText(d.statusText)
			row.timeFS:SetText(d.timeText)

			if d.kind == "LOCKED" then
				row.nameFS:SetTextColor(1.0, 0.92, 0.92)
				row.diffFS:SetTextColor(1.0, 0.78, 0.30)
				row.statusFS:SetTextColor(1.0, 0.38, 0.38)
				row.timeFS:SetTextColor(1.0, 0.85, 0.45)
			else
				row.nameFS:SetTextColor(0.90, 0.98, 0.92)
				row.diffFS:SetTextColor(0.60, 0.86, 1.0)
				row.statusFS:SetTextColor(0.32, 0.92, 0.50)
				row.timeFS:SetTextColor(0.65, 0.80, 0.70)
			end

			self:ApplyRowColors(row)

			-- Show Extend / Undo button only on actual saved raids
			if d.inst and d.inst.isRaid and d.inst.index then
				if d.inst.extended then
					row.extBtn.label:SetText("Unextend")
					row.extBtn.label:SetTextColor(1.0, 0.78, 0.25)
				else
					row.extBtn.label:SetText("Extend")
					row.extBtn.label:SetTextColor(0.80, 0.84, 0.90)
				end
				row.extBtn:Show()
			else
				row.extBtn:Hide()
			end

			row:Show()
		else
			row:Hide()
		end
	end
end

function RL:Toggle()
	if not self.frame then self:CreateUI() end
	if self.frame:IsShown() then
		self.frame:Hide()
	else
		self.frame:Show()
		self:RequestUpdate(true)
		self:ScanInstances()
	end
end

-- Event Driver ------------------------------------------------------

local driver = CreateFrame("Frame")
driver:RegisterEvent("ADDON_LOADED")
driver:RegisterEvent("PLAYER_ENTERING_WORLD")
driver:RegisterEvent("UPDATE_INSTANCE_INFO")
driver:RegisterEvent("RAID_INSTANCE_WELCOME")

driver:SetScript("OnEvent", function(_, event, arg1)
	if event == "ADDON_LOADED" and arg1 == ADDON_NAME then
		RaidLockoutDB = RaidLockoutDB or {}
		RL.showHeroics = (RaidLockoutDB.showHeroics == true)
		RL:CreateUI()
		if RaidLockoutDB.pos and RL.frame then
			RL.frame:ClearAllPoints()
			RL.frame:SetPoint(RaidLockoutDB.pos[1], UIParent, RaidLockoutDB.pos[2], RaidLockoutDB.pos[3], RaidLockoutDB.pos[4])
		end
		if RaidLockoutDB.btnPos and RL.toggleBtn then
			RL.toggleBtn:ClearAllPoints()
			RL.toggleBtn:SetPoint(RaidLockoutDB.btnPos[1], UIParent, RaidLockoutDB.btnPos[2], RaidLockoutDB.btnPos[3], RaidLockoutDB.btnPos[4])
		end
		PrintMsg("Loaded! Click the |cff00e5ffLocks|r pill or type |cffffff00/rlock|r to view Active vs Expired raids.")
	elseif event == "PLAYER_ENTERING_WORLD" or event == "RAID_INSTANCE_WELCOME" then
		RL:RequestUpdate(true)
	elseif event == "UPDATE_INSTANCE_INFO" then
		RL:ScanInstances()
	end
end)

-- Slash Commands ----------------------------------------------------

SLASH_RAIDLOCKOUT1 = "/rlock"
SLASH_RAIDLOCKOUT2 = "/lockout"
SLASH_RAIDLOCKOUT3 = "/raidlock"
SlashCmdList["RAIDLOCKOUT"] = function(msg)
	local arg = lower(tostring(msg or ""))
	if arg == "hidebtn" then
		if RL.toggleBtn then
			if RL.toggleBtn:IsShown() then RL.toggleBtn:Hide() else RL.toggleBtn:Show() end
		end
	else
		RL:Toggle()
	end
end
