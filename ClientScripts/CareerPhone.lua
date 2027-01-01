--- CareerPhone — UMG skeleton for the client-side career "phone" (Stage 0).
--- Shows the CareerCore view model: trade branches + levels, counts, recent logbook.
--- Toggle with Ctrl+Shift+P or the /career_phone chat command.
--- Built lazily on first open (HUD may not exist at mod load), then repainted on open.

local CareerCore = require("CareerCore")

local M = {}

M.KEY_LABEL = "Ctrl+Shift+P"

-- ── Pure text helpers (unit-tested) ────────────────────────────────────────

--- Format one branch row from the view model.
---@param branch table {branch, level, xp, nextXP, multiplier}
---@return string
function M.FormatBranch(branch)
  local level = tonumber(branch.level) or 1
  local xp = tonumber(branch.xp) or 0
  local nextXP = tonumber(branch.nextXP) or 0
  local mult = tonumber(branch.multiplier) or 1
  return string.format("%s  L%d  %d/%d XP  x%.2f", tostring(branch.branch), level, xp, nextXP, mult)
end

--- Build the full text set for the panel from a CareerCore view model.
---@param view table
---@return table {title=string, summary=string, branches=string[], log=string[]}
function M.BuildTexts(view)
  view = view or {}
  local branchLines, logLines = {}, {}
  for _, branch in ipairs(view.branches or {}) do
    branchLines[#branchLines + 1] = M.FormatBranch(branch)
  end
  local log = view.recentLog or {}
  for i = math.max(1, #log - 4), #log do
    local entry = log[i]
    logLines[#logLines + 1] = string.format("[%s] %s", tostring(entry.kind), tostring(entry.message))
  end
  local summary = string.format("Licences %d  |  Contracts %d  |  Logbook %d",
    tonumber(view.licenceCount) or 0, tonumber(view.contractCount) or 0, #log)
  return {
    title = "AMC Career",
    summary = summary,
    branches = branchLines,
    log = logLines,
    footer = M.KEY_LABEL .. " / /career_phone to close",
  }
end

-- ── UMG state ──────────────────────────────────────────────────────────────

local MAX_BRANCH_ROWS = 10
local MAX_LOG_ROWS = 5

local sizeBox = nil
local widgetRoot = nil
local summaryText = nil
local footerText = nil
local branchTexts = {}
local logTexts = {}
local isVisible = false

local function FLinearColor(r, g, b, a) return { R = r, G = g, B = b, A = a } end
local function FSlateColor(r, g, b, a) return { SpecifiedColor = FLinearColor(r, g, b, a), ColorUseRule = 0 } end

local function GetHudWidget()
  local PC = GetMyPlayerController()
  if not PC or not PC:IsValid() then return nil end
  local hud = PC:GetHUD()
  local hudClass = StaticFindObject("/Script/MotorTown.MotorTownInGameHUD")
  if not hud or not hud:IsValid() or not hudClass:IsValid() or not hud:IsA(hudClass) then
    return nil
  end
  ---@cast hud AMotorTownInGameHUD
  local widget = hud.HUDWidget
  if widget and widget:IsValid() then
    return widget
  end
  return nil
end

local function NewTextBlock(parent, name, size, rgb, text)
  local block = StaticConstructObject(StaticFindObject("/Script/UMG.TextBlock"), parent, FName(name))
  if not block or not block:IsValid() then return nil end
  block.Font.Size = size
  block:SetText(FText(text or ""))
  block:SetColorAndOpacity(FSlateColor(rgb[1], rgb[2], rgb[3], 1))
  return block
end

--- Build the widget tree under the HUD canvas. Returns false + failing step name
--- when something is missing so the log names the failure.
local function Build()
  if sizeBox and sizeBox:IsValid() then return true end

  local hudWidget = GetHudWidget()
  if not hudWidget then return false, "HUD widget not available" end
  local rootCanvas = hudWidget.RootCanvasPanel
  if not rootCanvas or not rootCanvas:IsValid() then return false, "RootCanvasPanel not available" end

  sizeBox = StaticConstructObject(StaticFindObject("/Script/UMG.SizeBox"), rootCanvas, FName("CareerPhoneSizeBox"))
  if not sizeBox or not sizeBox:IsValid() then sizeBox = nil; return false, "SizeBox" end
  sizeBox:SetWidthOverride(430)

  widgetRoot = StaticConstructObject(StaticFindObject("/Script/UMG.Border"), sizeBox, FName("CareerPhoneRoot"))
  if not widgetRoot or not widgetRoot:IsValid() then widgetRoot = nil; return false, "Border" end
  widgetRoot:SetBrushColor(FLinearColor(0.05, 0.06, 0.09, 0.94))
  widgetRoot:SetPadding({ Left = 20, Top = 14, Right = 20, Bottom = 14 })
  sizeBox:SetContent(widgetRoot)

  local vbox = StaticConstructObject(StaticFindObject("/Script/UMG.VerticalBox"), widgetRoot, FName("CareerPhoneVBox"))
  if not vbox or not vbox:IsValid() then return false, "VerticalBox" end
  widgetRoot:SetContent(vbox)

  local title = NewTextBlock(vbox, "CareerPhoneTitle", 16, { 0.0, 0.8, 1.0 }, M.BuildTexts({}).title)
  if title then
    local slot = vbox:AddChildToVerticalBox(title)
    if slot and slot:IsValid() then slot:SetPadding({ Bottom = 6 }) end
  end

  summaryText = NewTextBlock(vbox, "CareerPhoneSummary", 11, { 0.85, 0.85, 0.85 }, "")
  if summaryText then
    local slot = vbox:AddChildToVerticalBox(summaryText)
    if slot and slot:IsValid() then slot:SetPadding({ Bottom = 8 }) end
  end

  for i = 1, MAX_BRANCH_ROWS do
    local row = NewTextBlock(vbox, "CareerPhoneBranch" .. i, 11, { 0.9, 0.9, 0.9 }, "")
    if row then
      local slot = vbox:AddChildToVerticalBox(row)
      if slot and slot:IsValid() then slot:SetPadding({ Top = 1, Bottom = 1 }) end
      branchTexts[i] = row
    end
  end

  local logHeader = NewTextBlock(vbox, "CareerPhoneLogHeader", 12, { 0.0, 0.8, 1.0 }, "Recent log")
  if logHeader then
    local slot = vbox:AddChildToVerticalBox(logHeader)
    if slot and slot:IsValid() then slot:SetPadding({ Top = 10, Bottom = 4 }) end
  end

  for i = 1, MAX_LOG_ROWS do
    local row = NewTextBlock(vbox, "CareerPhoneLog" .. i, 10, { 0.75, 0.75, 0.75 }, "")
    if row then
      local slot = vbox:AddChildToVerticalBox(row)
      if slot and slot:IsValid() then slot:SetPadding({ Top = 1, Bottom = 1 }) end
      logTexts[i] = row
    end
  end

  footerText = NewTextBlock(vbox, "CareerPhoneFooter", 10, { 0.55, 0.55, 0.6 }, M.BuildTexts({}).footer)
  if footerText then
    local slot = vbox:AddChildToVerticalBox(footerText)
    if slot and slot:IsValid() then slot:SetPadding({ Top = 10 }) end
  end

  local canvasSlot = rootCanvas:AddChildToCanvas(sizeBox)
  if canvasSlot and canvasSlot:IsValid() then
    canvasSlot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    canvasSlot:SetAlignment({ X = 0.5, Y = 0.5 })
    canvasSlot:SetAutoSize(true)
  end

  sizeBox:SetVisibility(1) -- Collapsed until shown
  LogOutput("INFO", "[CareerPhone] Widget built")
  return true
end

--- Repaint the rows from the current career view model.
local function Refresh()
  if not widgetRoot or not widgetRoot:IsValid() then return end
  local texts = M.BuildTexts(CareerCore.GetViewModel())
  if summaryText and summaryText:IsValid() then summaryText:SetText(FText(texts.summary)) end
  for i = 1, MAX_BRANCH_ROWS do
    local row = branchTexts[i]
    if row and row:IsValid() then
      row:SetText(FText(texts.branches[i] or ""))
    end
  end
  for i = 1, MAX_LOG_ROWS do
    local row = logTexts[i]
    if row and row:IsValid() then
      row:SetText(FText(texts.log[i] or ""))
    end
  end
  if footerText and footerText:IsValid() then footerText:SetText(FText(texts.footer)) end
end

function M.Show()
  if not sizeBox or not sizeBox:IsValid() then
    local ok, step = Build()
    if not ok then
      LogOutput("WARN", "[CareerPhone] build failed at %s", tostring(step))
      return
    end
  end
  Refresh()
  sizeBox:SetVisibility(0) -- Visible
  isVisible = true
end

function M.Hide()
  if sizeBox and sizeBox:IsValid() then
    sizeBox:SetVisibility(1) -- Collapsed
  end
  isVisible = false
end

function M.Toggle()
  if isVisible then M.Hide() else M.Show() end
end

function M.IsVisible()
  return isVisible
end

-- ── Keybind ────────────────────────────────────────────────────────────────
local keybindOk, keybindErr = pcall(function()
  RegisterKeyBind(Key.P, { ModifierKey.CONTROL, ModifierKey.SHIFT }, function()
    ExecuteInGameThread(function()
      local ok, err = pcall(M.Toggle)
      if not ok then LogOutput("WARN", "[CareerPhone] toggle failed: %s", tostring(err)) end
    end)
  end)
end)
if not keybindOk then
  LogOutput("WARN", "[CareerPhone] keybind unavailable: %s", tostring(keybindErr))
end

return M
