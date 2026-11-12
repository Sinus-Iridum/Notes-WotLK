local NOTES_MAX_CHARS = 20000;
local NOTES_MAX_BACKUPS = 10;
local NOTES_MAX_BACKUP_BYTES = 8 * 1024 * 1024;
local NOTES_TRANSFER_MAX_CHARS = 500000;
-- v1.01.015: hardening pass; data safety, import validation, stable sorting, and lighter scroll refreshes.
local NOTE_TEMPLATE = { title = "new note", text = "", category = "General", favorite = false };

local selectedIndex = nil;
local visibleNoteIndexes = {};
local suppressTextChanged = false;
local suppressSearchChanged = false;
local suppressCategoryChanged = false;
local dirty = false;
local dirtyIndex = nil;
local dirtyText = nil;
local dirtyElapsed = 0;
local enhancementsCreated = false;
local Notes_BackupCurrentScope;
local notesToolsSpecialRegistered = false;
local transferSpecialRegistered = false;

local function Notes_Atan2(y, x)
    if (math.atan2) then return math.atan2(y, x); end
    if (x and x > 0) then return math.atan(y / x); end
    if (x and x < 0 and y >= 0) then return math.atan(y / x) + math.pi; end
    if (x and x < 0 and y < 0) then return math.atan(y / x) - math.pi; end
    if (y and y > 0) then return math.pi / 2; end
    if (y and y < 0) then return -math.pi / 2; end
    return 0;
end

NotesData = NotesData or {};
NotesData.notes = NotesData.notes or {};
NotesData.frame = NotesData.frame or {};
NotesData.settings = NotesData.settings or {};
NotesData.characters = NotesData.characters or {};
NotesData.backups = NotesData.backups or {};

local function Notes_Print(msg)
    if (DEFAULT_CHAT_FRAME and msg) then
        DEFAULT_CHAT_FRAME:AddMessage("|c333399ffNotes:|r "..tostring(msg), 1.0, 1.0, 1.0);
    end
end

local function Notes_CopyTable(src)
    local copy = {};
    if (type(src) == "table") then
        for k, v in pairs(src) do
            if (type(v) == "table") then
                copy[k] = Notes_CopyTable(v);
            else
                copy[k] = v;
            end
        end
    end
    return copy;
end

local function Notes_TruncateText(text, maxBytes)
    text = tostring(text or "");
    maxBytes = tonumber(maxBytes) or 0;
    if (maxBytes <= 0 or string.len(text) <= maxBytes) then return text; end

    local cut = maxBytes;
    while (cut > 0) do
        local nextByte = string.byte(text, cut + 1);
        if (not nextByte or nextByte < 128 or nextByte >= 192) then break; end
        cut = cut - 1;
    end
    return string.sub(text, 1, cut);
end

local function Notes_EstimateNotesBytes(notes)
    local total = 0;
    if (type(notes) ~= "table") then return total; end
    for i = 1, #notes do
        local note = notes[i];
        if (type(note) == "table") then
            total = total + string.len(tostring(note.title or ""));
            total = total + string.len(tostring(note.category or ""));
            total = total + string.len(tostring(note.text or ""));
            total = total + 64;
        end
    end
    return total;
end

local function Notes_GetCharacterKey()
    local realm = (GetRealmName and GetRealmName()) or "UnknownRealm";
    local name = (UnitName and UnitName("player")) or "UnknownChar";
    return realm.." - "..name;
end

local function Notes_EnsureData()
    NotesData = NotesData or {};
    NotesData.notes = NotesData.notes or {};
    NotesData.frame = NotesData.frame or {};
    NotesData.settings = NotesData.settings or {};
    NotesData.characters = NotesData.characters or {};
    NotesData.backups = NotesData.backups or {};

    if (NotesData.settings.scope ~= "char") then NotesData.settings.scope = "global"; end
    NotesData.settings.sortMode = NotesData.settings.sortMode or "created";
    if (NotesData.settings.sortMode == "manual") then NotesData.settings.sortMode = "created"; end
    NotesData.settings.searchText = NotesData.settings.searchText or "";
    NotesData.settings.categoryFilter = NotesData.settings.categoryFilter or "";
    NotesData.settings.fontSize = tonumber(NotesData.settings.fontSize) or 12;
    NotesData.settings.minimapAngle = tonumber(NotesData.settings.minimapAngle) or 225;
    if (NotesData.settings.minimapHide == nil) then NotesData.settings.minimapHide = false; end

    local key = Notes_GetCharacterKey();
    NotesData.characters[key] = NotesData.characters[key] or { notes = {} };
    NotesData.characters[key].notes = NotesData.characters[key].notes or {};
end

local function Notes_GetNotes()
    Notes_EnsureData();
    if (NotesData.settings.scope == "char") then
        return NotesData.characters[Notes_GetCharacterKey()].notes;
    end
    return NotesData.notes;
end

local function Notes_GetScopeLabel()
    Notes_EnsureData();
    if (NotesData.settings.scope == "char") then return "Character"; end
    return "Global";
end

local function Notes_Now()
    if (time) then return time(); end
    return 0;
end

local function Notes_FormatDate(t)
    t = tonumber(t or 0) or 0;
    if (t <= 0 or not date) then return ""; end
    return date("%d/%m/%Y %H:%M", t);
end

local function Notes_NormalizeNote(note)
    if (type(note) ~= "table") then return; end
    if (not note.title or note.title == "") then note.title = NOTES_UNTITLED or "untitled note"; end
    if (not note.text) then note.text = ""; end
    if (not note.category) then note.category = "General"; end
    if (note.favorite == nil) then note.favorite = false; end
    if (not note.created) then note.created = Notes_Now(); end
    if (not note.updated) then note.updated = note.created; end
end

local function Notes_NormalizeAllNotes()
    local notes = Notes_GetNotes();
    for i = 1, #notes do
        Notes_NormalizeNote(notes[i]);
    end
end

local function Notes_ClampSelection()
    local notes = Notes_GetNotes();
    if (not selectedIndex or not notes[selectedIndex]) then
        selectedIndex = nil;
    end
end

local function Notes_SetEditBoxText(box, text)
    if (box) then
        box:SetText(text or "");
        box:SetCursorPosition(0);
    end
end

local function Notes_UpdateStatus(text)
    if (NotesStatusText) then
        text = text or "";
        if (text == "Saved") then
            NotesStatusText:SetText("[Saved]");
        elseif (text == "Unsaved..." or text == "Unsaved") then
            NotesStatusText:SetText("[Unsaved]");
        elseif (text ~= "") then
            NotesStatusText:SetText("["..text.."]");
        else
            NotesStatusText:SetText("");
        end
    end
end

local function Notes_UpdateSelectedInfo()
    local notes = Notes_GetNotes();
    local note = selectedIndex and notes[selectedIndex];

    if (NotesScopeButton) then NotesScopeButton:SetText(Notes_GetScopeLabel()); end
    if (NotesSortButton) then
        local sortMode = NotesData.settings.sortMode or "created";
        if (sortMode == "manual") then sortMode = "created"; NotesData.settings.sortMode = "created"; end
        local sortText = string.upper(string.sub(sortMode, 1, 1))..string.sub(sortMode, 2);
        NotesSortButton:SetText("Sort: "..sortText);
    end
    if (NotesMinimapToggleButton) then NotesMinimapToggleButton:SetText("Minimap"); end

    if (NotesFavoriteButton) then
        NotesFavoriteButton:SetText(note and (note.favorite and "Unpin" or "Pin") or "Pin");
    end

    if (NotesCategoryBox and not NotesCategoryBox:HasFocus()) then
        suppressCategoryChanged = true;
        NotesCategoryBox:SetText(note and (note.category or "") or "");
        suppressCategoryChanged = false;
    end

    if (NotesCounterText) then
        local len = 0;
        if (TextBodyEditBox) then len = string.len(TextBodyEditBox:GetText() or ""); end
        NotesCounterText:SetText(tostring(len).."/"..tostring(NOTES_MAX_CHARS));
        if (len > (NOTES_MAX_CHARS - 1000)) then
            NotesCounterText:SetTextColor(1, 0.25, 0.25);
        else
            NotesCounterText:SetTextColor(0.8, 0.8, 0.8);
        end
    end
end

local function Notes_SetBodyText(text)
    if (TextBodyEditBox) then
        suppressTextChanged = true;
        TextBodyEditBox:SetText(text or "");
        TextBodyEditBox:SetCursorPosition(0);
        suppressTextChanged = false;
    end
    dirty = false;
    dirtyIndex = nil;
    dirtyText = nil;
    dirtyElapsed = 0;
    Notes_UpdateStatus("Saved");
    Notes_UpdateSelectedInfo();
end

local function Notes_MakeDefaultTitle()
    local notes = Notes_GetNotes();
    local base = NOTES_DEFAULT_TITLE or NOTE_TEMPLATE.title;
    if (#notes == 0) then return base; end
    return base.." "..tostring(#notes + 1);
end

local function Notes_ApplyEditorSafeZone()
    -- Keep the final usable line above the darker bottom parchment art.
    -- IMPORTANT: do not move or resize TextScrollFrame or either scrollbar here.
    -- The safe zone is created with scroll-child/editor padding only.
    if (TextScrollChildFrame and TextScrollChildFrame.SetHeight) then
        TextScrollChildFrame:SetHeight(306);
    end
    if (TextBodyEditBox) then
        if (TextBodyEditBox.SetHeight) then
            TextBodyEditBox:SetHeight(262);
        end
        if (TextBodyEditBox.SetTextInsets) then
            TextBodyEditBox:SetTextInsets(0, 0, 0, 44);
        end
    end
end

local function Notes_ApplyFontSize()
    Notes_EnsureData();
    if (TextBodyEditBox and TextBodyEditBox.SetFont and STANDARD_TEXT_FONT) then
        TextBodyEditBox:SetFont(STANDARD_TEXT_FONT, NotesData.settings.fontSize or 12, "");
    end
    Notes_ApplyEditorSafeZone();
    if (NotesFontButton) then NotesFontButton:SetText("Font "..tostring(NotesData.settings.fontSize or 12)); end
end

function Notes_FlushPendingText(skipRefresh)
    if (not dirty or not dirtyIndex) then return; end
    local notes = Notes_GetNotes();
    if (notes[dirtyIndex]) then
        notes[dirtyIndex].text = Notes_TruncateText(dirtyText, NOTES_MAX_CHARS);
        notes[dirtyIndex].updated = Notes_Now();
    end
    dirty = false;
    dirtyIndex = nil;
    dirtyText = nil;
    dirtyElapsed = 0;
    if (not skipRefresh) then
        Notes_UpdateStatus("Saved");
        Notes_UpdateSelectedInfo();
        NotesFrame_Update();
    end
end

local function Notes_MarkDirty(text)
    if (not selectedIndex) then return; end
    dirty = true;
    dirtyIndex = selectedIndex;
    dirtyText = Notes_TruncateText(text, NOTES_MAX_CHARS);
    dirtyElapsed = 0;
    Notes_UpdateStatus("Unsaved...");
    Notes_UpdateSelectedInfo();
end

local function Notes_MatchesFilter(note)
    local search = string.lower(NotesData.settings.searchText or "");
    local catFilter = string.lower(NotesData.settings.categoryFilter or "");

    if (catFilter ~= "") then
        local cat = string.lower(note.category or "");
        if (not string.find(cat, catFilter, 1, true)) then return false; end
    end

    if (search ~= "") then
        local title = string.lower(note.title or "");
        local text = string.lower(note.text or "");
        local cat = string.lower(note.category or "");
        if (not string.find(title, search, 1, true) and not string.find(text, search, 1, true) and not string.find(cat, search, 1, true)) then
            return false;
        end
    end

    return true;
end

local function Notes_BuildVisibleIndexes()
    local notes = Notes_GetNotes();
    visibleNoteIndexes = {};
    for i = 1, #notes do
        Notes_NormalizeNote(notes[i]);
        if (Notes_MatchesFilter(notes[i])) then
            tinsert(visibleNoteIndexes, i);
        end
    end

    local sortMode = NotesData.settings.sortMode or "created";
    if (sortMode == "manual") then sortMode = "created"; NotesData.settings.sortMode = "created"; end
    table.sort(visibleNoteIndexes, function(a, b)
        local na = notes[a] or {};
        local nb = notes[b] or {};
        if ((na.favorite and 1 or 0) ~= (nb.favorite and 1 or 0)) then
            return na.favorite and not nb.favorite;
        end
        if (sortMode == "title") then
            local ta = string.lower(na.title or "");
            local tb = string.lower(nb.title or "");
            if (ta == tb) then return a < b; end
            return ta < tb;
        elseif (sortMode == "category") then
            local ca = string.lower(na.category or "");
            local cb = string.lower(nb.category or "");
            if (ca == cb) then
                local ta = string.lower(na.title or "");
                local tb = string.lower(nb.title or "");
                if (ta == tb) then return a < b; end
                return ta < tb;
            end
            return ca < cb;
        elseif (sortMode == "edited") then
            local ua = tonumber(na.updated or 0);
            local ub = tonumber(nb.updated or 0);
            if (ua == ub) then return a < b; end
            return ua > ub;
        elseif (sortMode == "created") then
            local ca = tonumber(na.created or 0);
            local cb = tonumber(nb.created or 0);
            if (ca == cb) then return a < b; end
            return ca > cb;
        else
            return a < b;
        end
    end);
end

local function Notes_CycleSortMode()
    Notes_FlushPendingText();
    local mode = NotesData.settings.sortMode or "created";
    if (mode == "manual") then mode = "created"; end
    if (mode == "created") then mode = "title";
    elseif (mode == "title") then mode = "category";
    elseif (mode == "category") then mode = "edited";
    else mode = "created"; end
    NotesData.settings.sortMode = mode;
    NotesFrame_Update();
end

local function Notes_ToggleScope()
    Notes_FlushPendingText();
    NotesData.settings.scope = (NotesData.settings.scope == "char") and "global" or "char";
    selectedIndex = nil;
    Notes_SetBodyText("");
    NotesFrame_Update();
    Notes_Print("scope set to "..Notes_GetScopeLabel().." notes.");
end

local function Notes_Escape(s)
    s = tostring(s or "");
    s = string.gsub(s, "%%", "%%25");
    s = string.gsub(s, "\t", "%%09");
    s = string.gsub(s, "\r", "%%0D");
    s = string.gsub(s, "\n", "%%0A");
    return s;
end

local function Notes_Unescape(s)
    s = tostring(s or "");
    s = string.gsub(s, "%%0A", "\n");
    s = string.gsub(s, "%%0D", "\r");
    s = string.gsub(s, "%%09", "\t");
    s = string.gsub(s, "%%25", "%%");
    return s;
end

local function Notes_SerializeNotes(onlySelected)
    Notes_FlushPendingText();
    local notes = Notes_GetNotes();
    local lines = { "NOTES_EXPORT_V1" };
    for i = 1, #notes do
        if ((not onlySelected) or i == selectedIndex) then
            local n = notes[i];
            Notes_NormalizeNote(n);
            tinsert(lines, table.concat({
                Notes_Escape(n.title),
                Notes_Escape(n.category),
                n.favorite and "1" or "0",
                tostring(n.created or 0),
                tostring(n.updated or 0),
                Notes_Escape(n.text),
            }, "\t"));
        end
    end
    return table.concat(lines, "\n");
end

local function Notes_ParseExport(data)
    local imported = {};
    local malformed = 0;
    if (not data or data == "") then return imported, false, malformed; end
    data = string.gsub(data, "\r\n", "\n");
    data = string.gsub(data, "\r", "\n");

    local firstLine = string.match(data, "^([^\n]*)") or "";
    if (firstLine ~= "NOTES_EXPORT_V1") then
        return imported, false, malformed;
    end

    local first = true;
    for line in string.gmatch(data.."\n", "([^\n]*)\n") do
        if (first) then
            first = false;
        elseif (line and line ~= "") then
            local fields = {};
            for field in string.gmatch(line.."\t", "(.-)\t") do
                tinsert(fields, field);
            end
            if (#fields == 6) then
                local note = {
                    title = Notes_TruncateText(Notes_Unescape(fields[1]), 255),
                    category = Notes_TruncateText(Notes_Unescape(fields[2]), 128),
                    favorite = fields[3] == "1",
                    created = tonumber(fields[4]) or Notes_Now(),
                    updated = tonumber(fields[5]) or Notes_Now(),
                    text = Notes_TruncateText(Notes_Unescape(fields[6]), NOTES_MAX_CHARS),
                };
                Notes_NormalizeNote(note);
                tinsert(imported, note);
            else
                malformed = malformed + 1;
            end
        end
    end
    return imported, true, malformed;
end

local function Notes_GetTransferText()
    if (NotesTransferEditBox) then return NotesTransferEditBox:GetText() or ""; end
    return "";
end

local function Notes_SetTransferText(text)
    text = tostring(text or "");
    if (string.len(text) > NOTES_TRANSFER_MAX_CHARS) then
        Notes_Print("transfer text exceeds the safe 500,000-character limit; export fewer notes at once.");
        return false;
    end
    if (NotesTransferEditBox) then
        NotesTransferEditBox:SetText(text);
        NotesTransferEditBox:HighlightText();
        NotesTransferEditBox:SetFocus();
    end
    return true;
end

local function Notes_ShowTransferFrame(text)
    if (not NotesTransferFrame) then
        local f = CreateFrame("Frame", "NotesTransferFrame", UIParent);
        f:SetWidth(520); f:SetHeight(360);
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 0);
        f:SetFrameStrata("DIALOG");
        if (f.SetClampedToScreen) then f:SetClampedToScreen(true); end
        if (not transferSpecialRegistered and UISpecialFrames) then
            tinsert(UISpecialFrames, "NotesTransferFrame");
            transferSpecialRegistered = true;
        end
        f:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 11, right = 12, top = 12, bottom = 11 }
        });
        f:EnableMouse(true);
        f:SetMovable(true);
        f:RegisterForDrag("LeftButton");
        f:SetScript("OnDragStart", function(self) self:StartMoving(); end);
        f:SetScript("OnDragStop", function(self) self:StopMovingOrSizing(); end);

        local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormalLarge");
        title:SetPoint("TOP", f, "TOP", 0, -18);
        title:SetText("Notes Import / Export");

        local scroll = CreateFrame("ScrollFrame", "NotesTransferScrollFrame", f, "UIPanelScrollFrameTemplate");
        scroll:SetPoint("TOPLEFT", f, "TOPLEFT", 22, -48);
        scroll:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -34, 74);
        local edit = CreateFrame("EditBox", "NotesTransferEditBox", scroll);
        edit:SetMultiLine(true);
        edit:SetAutoFocus(false);
        edit:SetMaxLetters(NOTES_TRANSFER_MAX_CHARS);
        edit:SetWidth(455);
        edit:SetHeight(230);
        edit:SetFontObject(ChatFontNormal);
        scroll:SetScrollChild(edit);

        local function Btn(name, label, x, y, w, func)
            local b = CreateFrame("Button", name, f, "UIPanelButtonTemplate");
            b:SetWidth(w or 78); b:SetHeight(22);
            b:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", x, y);
            b:SetText(label);
            b:SetScript("OnClick", func);
            return b;
        end

        Btn(nil, "Export Sel", 22, 43, 82, function() Notes_SetTransferText(Notes_SerializeNotes(true)); end);
        Btn(nil, "Export All", 108, 43, 82, function() Notes_SetTransferText(Notes_SerializeNotes(false)); end);
        Btn(nil, "Merge", 194, 43, 66, function()
            Notes_FlushPendingText();
            local imported, validHeader, malformed = Notes_ParseExport(Notes_GetTransferText());
            if (not validHeader) then
                Notes_Print("import rejected: missing or invalid NOTES_EXPORT_V1 header.");
                return;
            end
            if (#imported == 0) then
                Notes_Print("import contains no valid notes; nothing changed.");
                return;
            end
            local notes = Notes_GetNotes();
            for i = 1, #imported do tinsert(notes, imported[i]); end
            NotesFrame_Update();
            Notes_Print("imported "..tostring(#imported).." note(s)"..((malformed > 0) and ("; skipped "..tostring(malformed).." malformed row(s).") or "."));
        end);
        Btn(nil, "Replace", 264, 43, 74, function()
            Notes_FlushPendingText();
            local imported, validHeader, malformed = Notes_ParseExport(Notes_GetTransferText());
            if (not validHeader) then
                Notes_Print("replace rejected: missing or invalid NOTES_EXPORT_V1 header.");
                return;
            end
            if (#imported == 0) then
                Notes_Print("replace rejected: import contains no valid notes.");
                return;
            end
            Notes_BackupCurrentScope("pre-import-replace");
            local notes = Notes_GetNotes();
            for i = #notes, 1, -1 do tremove(notes, i); end
            for i = 1, #imported do tinsert(notes, imported[i]); end
            selectedIndex = nil;
            Notes_SetBodyText("");
            NotesFrame_Update();
            Notes_Print("replaced with "..tostring(#imported).." note(s)"..((malformed > 0) and ("; skipped "..tostring(malformed).." malformed row(s).") or "."));
        end);
        Btn(nil, "Close", 418, 43, 78, function() f:Hide(); end);

        local help = f:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall");
        help:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 24, 20);
        help:SetText("Export text can be copied into another character/account. Import Merge keeps current notes; Replace overwrites current scope.");
        help:SetWidth(470);
        help:SetJustifyH("LEFT");
    end
    NotesTransferFrame:Show();
    Notes_SetTransferText(text or "");
end

Notes_BackupCurrentScope = function(label)
    Notes_FlushPendingText();
    Notes_EnsureData();
    local backup = {
        date = Notes_Now(),
        label = label or Notes_GetScopeLabel(),
        scope = NotesData.settings.scope or "global",
        charKey = Notes_GetCharacterKey(),
        notes = Notes_CopyTable(Notes_GetNotes()),
    };
    tinsert(NotesData.backups, 1, backup);
    while (#NotesData.backups > NOTES_MAX_BACKUPS) do tremove(NotesData.backups); end

    local totalBytes = 0;
    for i = 1, #NotesData.backups do
        totalBytes = totalBytes + Notes_EstimateNotesBytes(NotesData.backups[i].notes);
    end
    while (totalBytes > NOTES_MAX_BACKUP_BYTES and #NotesData.backups > 1) do
        local removed = tremove(NotesData.backups);
        totalBytes = totalBytes - Notes_EstimateNotesBytes(removed and removed.notes);
    end

    Notes_Print("backup created: "..Notes_FormatDate(backup.date)..".");
end

local function Notes_FindLatestBackupForCurrentScope()
    Notes_EnsureData();
    local scope = NotesData.settings.scope or "global";
    local key = Notes_GetCharacterKey();
    for i = 1, #NotesData.backups do
        local b = NotesData.backups[i];
        if (b and b.scope == scope and (scope == "global" or b.charKey == key)) then return b; end
    end
    return nil;
end

local function Notes_RestoreLatestBackup()
    local b = Notes_FindLatestBackupForCurrentScope();
    if (not b) then Notes_Print("no backup for current scope."); return; end
    Notes_BackupCurrentScope("pre-restore");
    local current = Notes_GetNotes();
    for i = #current, 1, -1 do tremove(current, i); end
    for i = 1, #(b.notes or {}) do tinsert(current, Notes_CopyTable(b.notes[i])); end
    selectedIndex = nil;
    Notes_SetBodyText("");
    NotesFrame_Update();
    Notes_Print("restored backup from "..Notes_FormatDate(b.date)..".");
end

StaticPopupDialogs["NOTES_EDIT_TITLE_POPUP"] = {
    text = NOTES_CHANGETITLE or "Rename note",
    button1 = NOTES_OK or OKAY,
    button2 = NOTES_CANCEL or CANCEL,
    OnShow = function(self, data)
        local index = data or selectedIndex;
        self.data = index;
        local notes = Notes_GetNotes();
        local title = "";
        if (index and notes[index]) then title = notes[index].title or ""; end
        self.editBox:SetText(title);
        self.editBox:SetFocus();
        self.editBox:HighlightText();
    end,
    OnAccept = function(self)
        Notes_ChangeTitle(self.editBox:GetText(), self.data or selectedIndex);
    end,
    EditBoxOnEnterPressed = function(self) StaticPopup_OnClick(self:GetParent(), 1); end,
    EditBoxOnEscapePressed = function(self) self:GetParent():Hide(); end,
    hasEditBox = true,
    maxLetters = 255,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
};

StaticPopupDialogs["NOTES_DELETE_CONFIRM"] = {
    text = "Delete selected note?",
    button1 = DELETE or "Delete",
    button2 = CANCEL or "Cancel",
    OnAccept = function() NotesFrame_DeleteNote(true); end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
};

StaticPopupDialogs["NOTES_CLEAR_CONFIRM"] = {
    text = "Clear all text from the selected note? A backup of the current scope will be created first.",
    button1 = ACCEPT or "Clear",
    button2 = CANCEL or "Cancel",
    OnAccept = function() Notes_ClearSelectedNote(true); end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
};

StaticPopupDialogs["NOTES_RESTORE_CONFIRM"] = {
    text = "Restore latest backup for the current scope? Current notes in this scope will be replaced.",
    button1 = ACCEPT or "Restore",
    button2 = CANCEL or "Cancel",
    OnAccept = function() Notes_RestoreLatestBackup(); end,
    timeout = 0,
    whileDead = true,
    hideOnEscape = true,
};

local NOTES_TEMPLATES = {
    { name = "Todo", category = "To-do", text = "TODO\n- [ ] \n- [ ] \n- [ ] \n" },
    { name = "Raid", category = "Raids", text = "RAID NOTES\nBoss:\nRole:\nAssignments:\nConsumables:\nLoot notes:\n" },
    { name = "PvP", category = "PvP", text = "PVP NOTES\nComp:\nKey cooldowns:\nFocus target:\nSwap calls:\nWeaknesses:\n" },
    { name = "Profession", category = "Professions", text = "PROFESSION PLAN\nMaterials needed:\nCrafts:\nCooldowns:\nShopping list:\n" },
    { name = "Macro", category = "Macros", text = "MACRO NOTES\nName:\nPurpose:\nMacro:\n#showtooltip\n" },
    { name = "Character", category = "Character", text = "CHARACTER PLAN\nSpec:\nGear goals:\nReputation:\nDaily/weekly tasks:\n" },
};

local function Notes_ApplyTemplate(template)
    if (not template) then return; end
    Notes_FlushPendingText();
    local notes = Notes_GetNotes();
    if (not selectedIndex or not notes[selectedIndex]) then
        NotesFrame_CreateNote();
    end
    local note = notes[selectedIndex];
    if (not note) then return; end
    note.category = template.category or note.category or "General";
    if (not note.title or note.title == NOTES_DEFAULT_TITLE or note.title == "new note") then note.title = template.name; end
    local current = (TextBodyEditBox and TextBodyEditBox:GetText()) or note.text or "";
    if (current ~= "") then current = current.."\n"; end
    note.text = Notes_TruncateText(current..(template.text or ""), NOTES_MAX_CHARS);
    note.updated = Notes_Now();
    Notes_SetBodyText(note.text);
    NotesFrame_Update();
end

local function Notes_ShowTemplatesFrame()
    if (not NotesTemplatesFrame) then
        local f = CreateFrame("Frame", "NotesTemplatesFrame", UIParent);
        f:SetWidth(155); f:SetHeight(190);
        f:SetPoint("TOPLEFT", NotesFrame, "TOPRIGHT", -8, -68);
        f:SetFrameStrata("DIALOG");
        if (f.SetClampedToScreen) then f:SetClampedToScreen(true); end
        f:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 16,
            insets = { left = 4, right = 4, top = 4, bottom = 4 }
        });
        f:SetBackdropColor(0, 0, 0, 0.95);
        local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall");
        title:SetPoint("TOP", f, "TOP", 0, -10);
        title:SetText("Templates");
        for i = 1, #NOTES_TEMPLATES do
            local tpl = NOTES_TEMPLATES[i];
            local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate");
            b:SetWidth(125); b:SetHeight(20);
            b:SetPoint("TOP", f, "TOP", 0, -12 - (i * 22));
            b:SetText(tpl.name);
            b:SetScript("OnClick", function() Notes_ApplyTemplate(tpl); f:Hide(); end);
        end
        local c = CreateFrame("Button", nil, f, "UIPanelButtonTemplate");
        c:SetWidth(125); c:SetHeight(20);
        c:SetPoint("BOTTOM", f, "BOTTOM", 0, 8);
        c:SetText("Close");
        c:SetScript("OnClick", function() f:Hide(); end);
    end
    if (NotesTemplatesFrame:IsVisible()) then NotesTemplatesFrame:Hide(); else NotesTemplatesFrame:Show(); end
end

local function Notes_UpdateMinimapButtonPosition()
    if (not NotesMinimapButton or not Minimap) then return; end
    local angle = NotesData.settings.minimapAngle or 225;
    local rad = math.rad(angle);
    local x = math.cos(rad) * 80;
    local y = math.sin(rad) * 80;
    NotesMinimapButton:ClearAllPoints();
    NotesMinimapButton:SetPoint("CENTER", Minimap, "CENTER", x, y);
    if (NotesData.settings.minimapHide) then NotesMinimapButton:Hide(); else NotesMinimapButton:Show(); end
end

local function Notes_CreateMinimapButton()
    if (NotesMinimapButton or not Minimap) then return; end
    local b = CreateFrame("Button", "NotesMinimapButton", Minimap);
    b:SetWidth(32); b:SetHeight(32);
    b:SetFrameStrata("MEDIUM");
    b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight");
    local icon = b:CreateTexture(nil, "BACKGROUND");
    icon:SetTexture("Interface\\AddOns\\Notes\\images\\frame-icon");
    icon:SetWidth(20); icon:SetHeight(20);
    icon:SetPoint("CENTER", b, "CENTER", 0, 0);
    local overlay = b:CreateTexture(nil, "OVERLAY");
    overlay:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder");
    overlay:SetWidth(54); overlay:SetHeight(54);
    overlay:SetPoint("TOPLEFT", b, "TOPLEFT", 0, 0);
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp");
    b:RegisterForDrag("LeftButton");
    b:SetScript("OnClick", function(self, button)
        if (button == "RightButton") then
            NotesData.settings.minimapHide = true;
            Notes_UpdateMinimapButtonPosition();
            Notes_UpdateSelectedInfo();
        else
            NotesFrame_Toggle();
        end
    end);
    b:SetScript("OnDragStart", function(self) self:SetScript("OnUpdate", Notes_MinimapButton_OnUpdate); end);
    b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil); end);
    b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT");
        GameTooltip:AddLine("Notes");
        GameTooltip:AddLine("Left-click: toggle notes", 1, 1, 1);
        GameTooltip:AddLine("Drag: move button", 1, 1, 1);
        GameTooltip:AddLine("Right-click: hide minimap button", 1, 1, 1);
        GameTooltip:Show();
    end);
    b:SetScript("OnLeave", function() GameTooltip:Hide(); end);
    Notes_UpdateMinimapButtonPosition();
end

function Notes_MinimapButton_OnUpdate(self)
    local mx, my = Minimap:GetCenter();
    local px, py = GetCursorPosition();
    local scale = Minimap:GetEffectiveScale();
    px = px / scale; py = py / scale;
    NotesData.settings.minimapAngle = math.deg(Notes_Atan2(py - my, px - mx));
    Notes_UpdateMinimapButtonPosition();
end

local function Notes_ToggleMinimapButton()
    NotesData.settings.minimapHide = not NotesData.settings.minimapHide;
    Notes_CreateMinimapButton();
    Notes_UpdateMinimapButtonPosition();
    Notes_UpdateSelectedInfo();
end

function Notes_ClearSelectedNote(force)
    local notes = Notes_GetNotes();
    if (not selectedIndex or not notes[selectedIndex]) then return; end
    if (not force) then
        StaticPopup_Show("NOTES_CLEAR_CONFIRM");
        return;
    end
    Notes_FlushPendingText();
    Notes_BackupCurrentScope("pre-clear-text");
    notes = Notes_GetNotes();
    if (selectedIndex and notes[selectedIndex]) then
        notes[selectedIndex].text = "";
        notes[selectedIndex].updated = Notes_Now();
        Notes_SetBodyText("");
        NotesFrame_Update();
    end
end

local function Notes_ToggleFavorite()
    Notes_FlushPendingText();
    local notes = Notes_GetNotes();
    if (selectedIndex and notes[selectedIndex]) then
        notes[selectedIndex].favorite = not notes[selectedIndex].favorite;
        notes[selectedIndex].updated = Notes_Now();
        NotesFrame_Update();
    end
end

local function Notes_CycleFontSize()
    local size = tonumber(NotesData.settings.fontSize) or 12;
    if (size < 14) then size = 14;
    elseif (size < 16) then size = 16;
    elseif (size < 18) then size = 18;
    else size = 12; end
    NotesData.settings.fontSize = size;
    Notes_ApplyFontSize();
end

local function Notes_ShowToolsFrame()
    if (not NotesToolsFrame) then
        local f = CreateFrame("Frame", "NotesToolsFrame", NotesFrame);
        f:SetWidth(190); f:SetHeight(264);
        f:SetFrameStrata("DIALOG");
        if (not notesToolsSpecialRegistered and UISpecialFrames) then
            tinsert(UISpecialFrames, "NotesToolsFrame");
            notesToolsSpecialRegistered = true;
        end
        f:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            tile = true, tileSize = 16, edgeSize = 16,
            insets = { left = 4, right = 4, top = 4, bottom = 4 }
        });
        f:SetBackdropColor(0, 0, 0, 0.95);
        local title = f:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall");
        title:SetPoint("TOP", f, "TOP", 0, -10);
        title:SetText("Notes Tools");
        local catLabel = f:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall");
        catLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -30);
        catLabel:SetText("Note Category");
        NotesCategoryBox = CreateFrame("EditBox", "NotesCategoryBox", f, "InputBoxTemplate");
        NotesCategoryBox:SetWidth(150); NotesCategoryBox:SetHeight(18);
        NotesCategoryBox:SetAutoFocus(false);
        NotesCategoryBox:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -48);
        NotesCategoryBox:SetMaxLetters(128);
        NotesCategoryBox:SetScript("OnTextChanged", function(self)
            if (suppressCategoryChanged) then return; end
            Notes_FlushPendingText();
            local notes = Notes_GetNotes();
            if (selectedIndex and notes[selectedIndex]) then
                notes[selectedIndex].category = Notes_TruncateText(self:GetText(), 128);
                notes[selectedIndex].updated = Notes_Now();
                NotesFrame_Update();
            end
        end);
        NotesCategoryBox:SetScript("OnEscapePressed", function(self) self:ClearFocus(); end);

        local filterLabel = f:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall");
        filterLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -72);
        filterLabel:SetText("Category Filter");
        NotesCategoryFilterBox = CreateFrame("EditBox", "NotesCategoryFilterBox", f, "InputBoxTemplate");
        NotesCategoryFilterBox:SetWidth(150); NotesCategoryFilterBox:SetHeight(18);
        NotesCategoryFilterBox:SetAutoFocus(false);
        NotesCategoryFilterBox:SetPoint("TOPLEFT", f, "TOPLEFT", 20, -90);
        NotesCategoryFilterBox:SetText(NotesData.settings.categoryFilter or "");
        NotesCategoryFilterBox:SetScript("OnTextChanged", function(self)
            if (suppressSearchChanged) then return; end
            Notes_FlushPendingText();
            NotesData.settings.categoryFilter = self:GetText() or "";
            NotesFrame_Update();
        end);
        NotesCategoryFilterBox:SetScript("OnEscapePressed", function(self) self:ClearFocus(); end);

        local function Tool(label, y, func)
            local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate");
            b:SetWidth(138); b:SetHeight(20);
            b:SetPoint("TOP", f, "TOP", 0, y);
            b:SetText(label);
            b:SetScript("OnClick", func);
            return b;
        end
        Tool("Templates", -118, Notes_ShowTemplatesFrame);
        Tool("Import/Export", -140, function() Notes_ShowTransferFrame(Notes_SerializeNotes(false)); end);
        Tool("Backup", -162, function() Notes_BackupCurrentScope("manual"); end);
        Tool("Restore", -184, function() StaticPopup_Show("NOTES_RESTORE_CONFIRM"); end);
        Tool("Font Size", -206, Notes_CycleFontSize);
        Tool("Clear Text", -228, Notes_ClearSelectedNote);
    end
    NotesToolsFrame:ClearAllPoints();
    if (NotesToolsButton) then
        NotesToolsFrame:SetPoint("TOPRIGHT", NotesToolsButton, "BOTTOMRIGHT", 0, -2);
    else
        NotesToolsFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 0);
    end
    Notes_UpdateSelectedInfo();
    if (NotesToolsFrame:IsVisible()) then NotesToolsFrame:Hide(); else NotesToolsFrame:Show(); end
end

local function Notes_CreateEnhancements()
    if (enhancementsCreated or not NotesFrame) then return; end
    enhancementsCreated = true;

    local function MakeLabel(name, parent, text, x, y, width)
        local fs = parent:CreateFontString(name, "ARTWORK", "GameFontNormalSmall");
        fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y);
        fs:SetWidth(width or 80);
        fs:SetJustifyH("LEFT");
        fs:SetText(text);
        return fs;
    end
    local function MakeButton(name, text, x, y, w, func)
        local b = CreateFrame("Button", name, NotesFrame, "UIPanelButtonTemplate");
        b:SetWidth(w or 70); b:SetHeight(20);
        b:SetPoint("TOPLEFT", NotesFrame, "TOPLEFT", x, y);
        b:SetText(text);
        b:SetScript("OnClick", func);
        return b;
    end

    MakeLabel(nil, NotesFrame, "Search", 104, -48, 44);
    local search = CreateFrame("EditBox", "NotesSearchBox", NotesFrame, "InputBoxTemplate");
    search:SetWidth(170); search:SetHeight(18);
    search:SetAutoFocus(false);
    search:SetPoint("TOPLEFT", NotesFrame, "TOPLEFT", 154, -45);
    search:SetScript("OnTextChanged", function(self)
        if (suppressSearchChanged) then return; end
        Notes_FlushPendingText();
        NotesData.settings.searchText = self:GetText() or "";
        NotesFrame_Update();
    end);
    search:SetScript("OnEscapePressed", function(self) self:ClearFocus(); end);

    -- Category filtering and per-note category editing live in Tools. This keeps the main frame art clean.
    NotesScopeButton = MakeButton("NotesScopeButton", "Global", 326, -45, 58, Notes_ToggleScope);
    NotesSortButton = MakeButton("NotesSortButton", "Sort", 388, -45, 118, Notes_CycleSortMode);
    NotesFavoriteButton = MakeButton("NotesFavoriteButton", "Pin", 510, -45, 42, Notes_ToggleFavorite);
    NotesToolsButton = MakeButton("NotesToolsButton", "Tools", 556, -45, 50, Notes_ShowToolsFrame);
    NotesMinimapToggleButton = MakeButton("NotesMinimapToggleButton", "Minimap", 610, -45, 60, Notes_ToggleMinimapButton);

    NotesStatusText = NotesFrame:CreateFontString("NotesStatusText", "ARTWORK", "GameFontHighlightSmall");
    NotesStatusText:SetPoint("BOTTOMLEFT", NotesFrame, "BOTTOMLEFT", 326, 18);
    NotesStatusText:SetWidth(72);
    NotesStatusText:SetJustifyH("LEFT");

    NotesCounterText = NotesFrame:CreateFontString("NotesCounterText", "ARTWORK", "GameFontDisableSmall");
    NotesCounterText:SetPoint("BOTTOMLEFT", NotesFrame, "BOTTOMLEFT", 402, 18);
    NotesCounterText:SetWidth(92);
    NotesCounterText:SetJustifyH("LEFT");

    -- Font is controlled from the Tools popup.

    suppressSearchChanged = true;
    Notes_SetEditBoxText(NotesSearchBox, NotesData.settings.searchText or "");
    if (NotesCategoryFilterBox) then Notes_SetEditBoxText(NotesCategoryFilterBox, NotesData.settings.categoryFilter or ""); end
    suppressSearchChanged = false;

    Notes_ApplyFontSize();
    Notes_CreateMinimapButton();
end

function Notes_RestoreFramePosition()
    if (not NotesFrame) then return; end
    Notes_EnsureData();
    local pos = NotesData.frame;
    NotesFrame:ClearAllPoints();
    if (pos and pos.point and pos.relativePoint) then
        NotesFrame:SetPoint(pos.point, UIParent, pos.relativePoint, pos.x or 0, pos.y or 0);
    else
        NotesFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 0);
    end
end

function Notes_SaveFramePosition()
    Notes_FlushPendingText();
    if (not NotesFrame) then return; end
    Notes_EnsureData();
    local point, relativeTo, relativePoint, x, y = NotesFrame:GetPoint(1);
    NotesData.frame = {
        point = point or "CENTER",
        relativePoint = relativePoint or point or "CENTER",
        x = x or 0,
        y = y or 0,
    };
end

function Notes_OnHide()
    if (NotesToolsFrame and NotesToolsFrame:IsShown()) then NotesToolsFrame:Hide(); end
    if (NotesTemplatesFrame and NotesTemplatesFrame:IsShown()) then NotesTemplatesFrame:Hide(); end
    if (NotesTransferFrame and NotesTransferFrame:IsShown()) then NotesTransferFrame:Hide(); end
    Notes_SaveFramePosition();
end

function Notes_OnLoad(self)
    Notes_EnsureData();
    self:RegisterEvent("ADDON_LOADED");
    self:RegisterEvent("PLAYER_LOGOUT");
    if (self.SetClampedToScreen) then self:SetClampedToScreen(true); end
    self:SetScript("OnShow", NotesFrame_OnShow);
    self:SetScript("OnHide", Notes_OnHide);
    self:SetScript("OnUpdate", Notes_OnUpdate);
    tinsert(UISpecialFrames, "NotesFrame");
    Notes_InitSlashCommandHandler();
end

function Notes_InitSlashCommandHandler()
    SLASH_NOTES1 = "/note";
    SLASH_NOTES2 = "/notes";
    SlashCmdList["NOTES"] = function(msg) Notes_SlashCommandHandler(msg); end;
end

function Notes_SlashCommandHandler(msg)
    msg = msg or "";
    local lower = string.lower(msg);
    if (lower == "reload") then
        Notes_FlushPendingText();
        ReloadUI();
    elseif (lower == "new") then
        NotesFrame_CreateNote(); NotesFrame_Toggle(true);
    elseif (lower == "copy") then
        NotesFrame_CopyNote(); NotesFrame_Toggle(true);
    elseif (lower == "delete") then
        NotesFrame_DeleteNote();
    elseif (lower == "backup") then
        Notes_BackupCurrentScope("slash");
    elseif (lower == "restore") then
        StaticPopup_Show("NOTES_RESTORE_CONFIRM");
    elseif (lower == "export") then
        Notes_ShowTransferFrame(Notes_SerializeNotes(false)); NotesFrame_Toggle(true);
    elseif (lower == "scope") then
        Notes_ToggleScope(); NotesFrame_Toggle(true);
    elseif (string.sub(lower, 1, 7) == "search ") then
        Notes_FlushPendingText();
        NotesData.settings.searchText = string.sub(msg, 8);
        if (NotesSearchBox) then suppressSearchChanged = true; NotesSearchBox:SetText(NotesData.settings.searchText); suppressSearchChanged = false; end
        NotesFrame_Update(); NotesFrame_Toggle(true);
    elseif (lower == "minimap") then
        Notes_ToggleMinimapButton();
    elseif (lower == "help") then
        Notes_Print("/notes toggles. Commands: new, copy, delete, backup, restore, export, scope, search <text>, minimap, reload.");
    else
        NotesFrame_Toggle();
    end
end

function Notes_OnEvent(self, event, ...)
    if (event == "PLAYER_LOGOUT") then
        Notes_FlushPendingText(true);
        return;
    end
    if (event == "ADDON_LOADED") then
        local addonName = ...;
        if (addonName == "Notes") then
            Notes_EnsureData();
            Notes_NormalizeAllNotes();
            Notes_RestoreFramePosition();
            Notes_CreateEnhancements();
            NotesFrame_Update();
            Notes_Print("loaded.");
        end
    end
end

function Notes_OnUpdate(self, elapsed)
    if (dirty) then
        dirtyElapsed = dirtyElapsed + (elapsed or 0);
        if (dirtyElapsed >= 0.45) then
            Notes_FlushPendingText();
        end
    end
end

function NotesFrame_Toggle(forceShow)
    if (forceShow) then
        NotesFrame:Show();
    elseif (NotesFrame:IsVisible()) then
        NotesFrame:Hide();
    else
        NotesFrame:Show();
    end
end

function NotesFrame_OnShow()
    Notes_EnsureData();
    Notes_CreateEnhancements();
    Notes_NormalizeAllNotes();
    Notes_ClampSelection();
    if (selectedIndex and Notes_GetNotes()[selectedIndex]) then
        Notes_SetBodyText(Notes_GetNotes()[selectedIndex].text or "");
    else
        Notes_SetBodyText("");
    end
    NotesFrame_Update();
end

function NotesFrame_RefreshVisibleRows()
    if (NotesFrameHighlightFrame) then NotesFrameHighlightFrame:Hide(); end
    if (not NotesFrameScrollFrame or not NotesFrameScrollFrame.buttons) then return; end

    local numEntries = #visibleNoteIndexes;
    local buttons = NotesFrameScrollFrame.buttons;
    local numButtons = #buttons;
    local scrollOffset = HybridScrollFrame_GetOffset(NotesFrameScrollFrame) or 0;
    local buttonHeight = (buttons[1] and buttons[1]:GetHeight()) or 16;
    local displayedHeight = 0;
    local notes = Notes_GetNotes();
    local maxListTextHeight = 330; -- keep note rows above the original New/Copy/Delete button art; scrollbar geometry is untouched

    for i = 1, numButtons do
        local visibleIndex = i + scrollOffset;
        local noteIndex = visibleNoteIndexes[visibleIndex];
        local button = buttons[i];
        if ((displayedHeight + buttonHeight) > maxListTextHeight) then
            button.index = nil;
            if (button.tag) then button.tag:SetText(""); end
            if (button.groupMates) then button.groupMates:SetText(""); end
            button:Hide();
        elseif (noteIndex and notes[noteIndex]) then
            local note = notes[noteIndex];
            local title = note.title or (NOTES_UNTITLED or "untitled note");
            if (note.favorite) then title = "[*] "..title; end
            button.index = noteIndex;
            button:SetText(title);
            if (button.tag) then button.tag:SetText(Notes_FormatDate(note.updated)); end
            if (button.groupMates) then button.groupMates:SetText(""); button.groupMates:Hide(); end
            button:Show();
            button:SetNormalTexture("");
            button:SetHighlightTexture("");
            if (button.normalText) then button.normalText:SetTextColor(NORMAL_FONT_COLOR.r, NORMAL_FONT_COLOR.g, NORMAL_FONT_COLOR.b); end
            if (noteIndex == selectedIndex and NotesFrameHighlightFrame) then
                NotesFrameHighlightFrame:SetParent(button);
                NotesFrameHighlightFrame:SetPoint("TOPLEFT", button, "TOPLEFT", 0, 0);
                NotesFrameHighlightFrame:SetPoint("BOTTOMRIGHT", button, "BOTTOMRIGHT", 0, 0);
                NotesFrameHighlightFrame:Show();
            end
        else
            button.index = nil;
            if (button.tag) then button.tag:SetText(""); end
            if (button.groupMates) then button.groupMates:SetText(""); end
            button:Hide();
        end
        if ((displayedHeight + buttonHeight) <= maxListTextHeight) then
            displayedHeight = displayedHeight + buttonHeight;
        end
    end
    HybridScrollFrame_Update(NotesFrameScrollFrame, numEntries * buttonHeight, displayedHeight);
end

function NotesFrame_Update()
    Notes_EnsureData();
    Notes_NormalizeAllNotes();
    Notes_ClampSelection();
    Notes_BuildVisibleIndexes();

    if (selectedIndex) then
        local selectedVisible = false;
        for i = 1, #visibleNoteIndexes do
            if (visibleNoteIndexes[i] == selectedIndex) then selectedVisible = true; break; end
        end
        if (not selectedVisible) then
            selectedIndex = nil;
            Notes_SetBodyText("");
        end
    end

    Notes_UpdateSelectedInfo();
    local totalNotes = #Notes_GetNotes();

    if (EmptyNotesFrame) then
        if (totalNotes == 0) then EmptyNotesFrame:Show(); else EmptyNotesFrame:Hide(); end
    end
    if (EditNotesFrame) then
        if (selectedIndex) then EditNotesFrame:Show(); else EditNotesFrame:Hide(); end
    end

    NotesFrame_RefreshVisibleRows();
end

function Notes_OnMouseDown(frame, button)
    if (button == "RightButton" and IsControlKeyDown()) then frame:StartMoving(); end
end

function Notes_OnMouseUp(frame, button)
    if (button == "RightButton") then frame:StopMovingOrSizing(); Notes_SaveFramePosition(); end
end

function NotesFrame_SelectNote(index)
    Notes_FlushPendingText();
    local notes = Notes_GetNotes();
    if (index and notes[index]) then
        selectedIndex = index;
        Notes_SetBodyText(notes[index].text or "");
    else
        selectedIndex = nil;
        Notes_SetBodyText("");
    end
    NotesFrame_Update();
end

function NotesFrame_CreateNote()
    Notes_FlushPendingText();
    local notes = Notes_GetNotes();
    local now = Notes_Now();
    local newNote = Notes_CopyTable(NOTE_TEMPLATE);
    newNote.title = Notes_MakeDefaultTitle();
    newNote.created = now;
    newNote.updated = now;
    tinsert(notes, newNote);
    NotesFrame_SelectNote(#notes);
end

function NotesFrame_CopyNote()
    Notes_FlushPendingText();
    local notes = Notes_GetNotes();
    if (selectedIndex and notes[selectedIndex]) then
        local copyNote = Notes_CopyTable(notes[selectedIndex]);
        copyNote.title = Notes_TruncateText((copyNote.title or (NOTES_UNTITLED or "untitled note")).." copy", 255);
        copyNote.text = Notes_TruncateText(copyNote.text, NOTES_MAX_CHARS);
        copyNote.created = Notes_Now();
        copyNote.updated = copyNote.created;
        local newIndex = selectedIndex + 1;
        tinsert(notes, newIndex, copyNote);
        NotesFrame_SelectNote(newIndex);
    end
end

function NotesFrame_DeleteNote(force)
    if (not selectedIndex or not Notes_GetNotes()[selectedIndex]) then return; end
    if (not force) then StaticPopup_Show("NOTES_DELETE_CONFIRM"); return; end
    Notes_FlushPendingText();
    local notes = Notes_GetNotes();
    if (selectedIndex and notes[selectedIndex]) then
        local oldIndex = selectedIndex;
        tremove(notes, selectedIndex);
        if (#notes > 0) then
            selectedIndex = math.min(oldIndex, #notes);
            NotesFrame_SelectNote(selectedIndex);
        else
            NotesFrame_SelectNote(nil);
        end
    end
end

function NotesFrameScrollFrame_OnLoad(self)
    HybridScrollFrame_OnLoad(self);
    self.update = NotesFrame_RefreshVisibleRows;
    HybridScrollFrame_CreateButtons(self, "NotesFrameTitleButtonTemplate");
end

function NotesFrameTitleButton_OnLoad(self)
    self:RegisterForClicks("LeftButtonUp", "RightButtonUp");
    self:SetWidth(286);
    if (self.normalText) then
        self.normalText:SetWidth(156);
        self.normalText:SetJustifyH("LEFT");
    end
    if (self.tag) then
        self.tag:SetWidth(96);
        self.tag:SetJustifyH("RIGHT");
        if (self.tag.SetFont and STANDARD_TEXT_FONT) then
            self.tag:SetFont(STANDARD_TEXT_FONT, 8, "");
        elseif (self.tag.SetFontObject) then
            self.tag:SetFontObject(GameFontDisableSmall);
        end
    end
    if (self.groupMates) then self.groupMates:Hide(); end
    if (self.check and self.normalText) then self.check:SetPoint("LEFT", self.normalText, "RIGHT", 2, 0); end
end

function NotesFrameTitleButton_OnEvent(self, event, ...)
    if (GameTooltip:IsOwned(self)) then GameTooltip:Hide(); end
end

function NotesFrameTitleButton_OnClick(self, button)
    if (not self.index) then return; end
    if (button == "LeftButton") then
        NotesFrame_SelectNote(self.index);
    elseif (button == "RightButton") then
        NotesFrame_SelectNote(self.index);
        StaticPopup_Show("NOTES_EDIT_TITLE_POPUP", nil, nil, self.index);
    end
end

function Notes_OnTextChanged()
    if (suppressTextChanged) then return; end
    if (not selectedIndex or not NotesData) then return; end
    Notes_MarkDirty(TextBodyEditBox:GetText() or "");
end

function Notes_ChangeTitle(newTitle, index)
    Notes_FlushPendingText();
    local notes = Notes_GetNotes();
    index = index or selectedIndex;
    if (index and notes[index]) then
        if (not newTitle or newTitle == "") then newTitle = NOTES_UNTITLED or "untitled note"; end
        notes[index].title = Notes_TruncateText(newTitle, 255);
        notes[index].updated = Notes_Now();
        NotesFrame_Update();
    end
end

function NotesFrameTitleButton_OnEnter(self)
    if (self.normalText) then self.normalText:SetTextColor(HIGHLIGHT_FONT_COLOR.r, HIGHLIGHT_FONT_COLOR.g, HIGHLIGHT_FONT_COLOR.b); end
    if (self.index and GameTooltip) then
        local note = Notes_GetNotes()[self.index];
        if (note) then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
            GameTooltip:AddLine(note.title or "Note");
            GameTooltip:AddLine("Category: "..(note.category or ""), 1, 1, 1);
            GameTooltip:AddLine("Edited: "..Notes_FormatDate(note.updated), 1, 1, 1);
            GameTooltip:AddLine("Right-click to rename", 0.8, 0.8, 0.8);
            GameTooltip:Show();
        end
    end
end

function NotesFrameTitleButton_OnLeave(self)
    if (self.normalText) then self.normalText:SetTextColor(NORMAL_FONT_COLOR.r, NORMAL_FONT_COLOR.g, NORMAL_FONT_COLOR.b); end
    GameTooltip:Hide();
end
