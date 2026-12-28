import QtQuick
import qs
import qs.sdk
import qs as Shell

// Reorders Serpantinum's built-in idle pipeline to:
//   Lock Session -> Dim Screen -> Display Off (DPMS) -> System Suspend
// It patches the runtime Idle service and the Idle settings tab at runtime;
// no shell files are modified.
PluginMain {
    id: root

    readonly property var actionOrder: ["lock", "dim", "dpms", "suspend"]

    property var idle: null
    property var idleTab: null
    property var realActions: ({})
    property var realIdleSettings: ({})
    property var originalHandlers: null
    property bool migrationChecked: false
    property bool lockedDimActive: false
    property real savedBrightness: -1
    property int tabCards: 0
    property bool cleaning: false
    property var noticeItem: null
    property string lastNoticeText: ""

    function logInfo(msg) {
        if (root.plugin && root.plugin.log) root.plugin.log.info(String(msg));
    }

    function logWarn(msg) {
        if (root.plugin && root.plugin.log) root.plugin.log.warn(String(msg));
    }

    function t(key, fallback) {
        return (root.plugin && root.plugin.t) ? root.plugin.t(key, fallback) : fallback;
    }

    function clone(value) {
        if (value === undefined || value === null) return value;
        try { return JSON.parse(JSON.stringify(value)); } catch (e) { return value; }
    }

    function hasShellSettings() {
        let p = root.plugin;
        if (!p || !p.permissions || !p.shellSettings) return false;
        if (p.permissions.has) return p.permissions.has("shell-settings");
        return !!(p.permissions.granted && p.permissions.granted.indexOf("shell-settings") !== -1);
    }

    function defaultSettings() {
        if (root.idle && root.idle.defaultIdleSettings) return root.idle.defaultIdleSettings;
        return {
            "enabled": false,
            "manualInhibit": false,
            "lockOnSleep": true,
            "actions": {
                "dim": { "id": "dim", "name": "Dim Screen", "timeout": 120, "enabled": true, "respectInhibitors": true, "mprisInhibit": true, "warningTimeout": 0, "warningCommand": "", "beforeCommand": "", "resumeCommand": "", "isCustom": false },
                "lock": { "id": "lock", "name": "Lock Session", "timeout": 300, "enabled": true, "respectInhibitors": true, "mprisInhibit": true, "warningTimeout": 10, "warningCommand": "", "beforeCommand": "", "resumeCommand": "", "isCustom": false },
                "dpms": { "id": "dpms", "name": "Display Off (DPMS)", "timeout": 360, "enabled": true, "respectInhibitors": true, "mprisInhibit": true, "warningTimeout": 0, "warningCommand": "", "beforeCommand": "", "resumeCommand": "", "isCustom": false },
                "suspend": { "id": "suspend", "name": "System Suspend", "timeout": 600, "enabled": true, "respectInhibitors": true, "mprisInhibit": true, "warningTimeout": 30, "warningCommand": "", "beforeCommand": "", "resumeCommand": "", "isCustom": false }
            },
            "customActions": []
        };
    }

    function readRawIdle() {
        let defs = root.defaultSettings();
        let value = null;
        try {
            if (root.hasShellSettings()) value = root.plugin.shellSettings.get("idle", null);
        } catch (e) {}
        if (value && typeof value === "object") {
            root.realIdleSettings = root.clone(value);
        } else if (!root.realIdleSettings || !root.realIdleSettings.actions) {
            root.realIdleSettings = root.clone(defs);
        }
        return root.realIdleSettings;
    }

    function timeoutOf(act) {
        if (!act) return 300;
        let value = Number(act.timeout);
        if (!isNaN(value) && value > 0) return Math.max(1, Math.round(value));
        let defs = root.defaultSettings();
        let id = String(act.id || "").toLowerCase();
        if (defs.actions && defs.actions[id]) {
            let fallback = Number(defs.actions[id].timeout);
            if (!isNaN(fallback) && fallback > 0) return Math.round(fallback);
        }
        return 300;
    }

    function compose() {
        let defs = root.defaultSettings();
        let base = root.readRawIdle();
        let rawActs = (base && base.actions) ? base.actions : {};
        let actions = {};
        for (let i = 0; i < root.actionOrder.length; i++) {
            let aid = root.actionOrder[i];
            let def = (defs.actions && defs.actions[aid]) ? defs.actions[aid] : {};
            actions[aid] = Object.assign({}, def, rawActs[aid] || {});
            actions[aid].id = aid;
        }
        let customs = (base && Array.isArray(base.customActions)) ? base.customActions.slice() : [];
        return { "base": base, "defs": defs, "actions": actions, "customs": customs };
    }

    function valid(actionObj) {
        if (!actionObj) return false;
        let aid = String(actionObj.id || "").toLowerCase();
        let idx = root.actionOrder.indexOf(aid);
        if (idx === -1) return true;
        let acts = root.realActions || {};
        let mine = acts[aid] || actionObj;
        let myTimeout = root.timeoutOf(mine);
        for (let j = idx + 1; j < root.actionOrder.length; j++) {
            let next = acts[root.actionOrder[j]];
            if (!next) continue;
            let nextEnabled = next.enabled !== undefined ? next.enabled : true;
            if (nextEnabled && myTimeout >= root.timeoutOf(next)) return false;
        }
        return true;
    }

    function buildAllActions(composed) {
        let list = [];
        for (let i = 0; i < root.actionOrder.length; i++) {
            let aid = root.actionOrder[i];
            list.push(Object.assign({}, composed.actions[aid]));
        }
        for (let j = 0; j < composed.customs.length; j++) list.push(composed.customs[j]);
        return list;
    }

    // Built-in validation must accept our reordered pipeline. The Idle service
    // checks actions in its hard-coded dim/lock/dpms/suspend order; keeping the
    // "next" timeouts huge makes its built-in check accept every built-in
    // action, while our wrapped handlers enforce the real Lock < Dim < DPMS <
    // Suspend order and the Idle tab cards get their own patched validity.
    function applyIdle() {
        if (!root.hasShellSettings()) return false;
        let id = Shell.ShellRouter ? Shell.ShellRouter.idleService : null;
        if (!id || !id.defaultIdleSettings) return false;
        if (root.idle !== id) {
            if (root.idle) root.restoreIdle(root.idle);
            root.idle = id;
            root.installHandlers(id);
        }
        let composed = root.compose();
        root.realActions = composed.actions;

        let fake = root.clone(composed.base);
        if (!fake || typeof fake !== "object") fake = {};
        let fakeActs = {};
        for (let i = 0; i < root.actionOrder.length; i++) {
            let aid = root.actionOrder[i];
            fakeActs[aid] = Object.assign({}, composed.actions[aid]);
            fakeActs[aid].timeout = (aid === "dim") ? 1 : 1000000000;
        }
        fake.actions = fakeActs;
        if (!fake.customActions) fake.customActions = composed.customs;
        id.idleSettings = fake;
        id.allActions = root.buildAllActions(composed);

        root.maybeMigrate();
        root.syncTab();
        return true;
    }

    function maybeMigrate() {
        if (root.migrationChecked) return;
        if (!root.hasShellSettings() || !root.idle) return;
        root.migrationChecked = true;
        let already = false;
        try { already = root.plugin.setting("orderMigrated", false) === true; } catch (e) {}
        if (already) return;
        let defs = root.defaultSettings();
        let cur = null;
        try { cur = root.plugin.shellSettings.get("idle", null); } catch (e) {}
        if (!cur || typeof cur !== "object") cur = root.clone(defs);
        let actions = Object.assign({}, cur.actions || {});
        let dimAct = Object.assign({}, defs.actions.dim, actions.dim || {});
        let lockAct = Object.assign({}, defs.actions.lock, actions.lock || {});
        let dimT = root.timeoutOf(dimAct);
        let lockT = root.timeoutOf(lockAct);
        if (dimT < lockT) {
            actions.dim = Object.assign({}, actions.dim || {}, { "timeout": lockT });
            actions.lock = Object.assign({}, actions.lock || {}, { "timeout": dimT });
            let next = Object.assign({}, cur, { "actions": actions });
            try {
                root.plugin.shellSettings.set("idle", next);
                root.logInfo("migrated idle timeouts: lock=" + dimT + "s, dim=" + lockT + "s");
            } catch (e) {
                root.logWarn("timeout migration failed: " + e);
            }
        }
        try { root.plugin.setSetting("orderMigrated", true); } catch (e) {}
    }

    function startLockedDim() {
        if (root.lockedDimActive) return;
        root.lockedDimActive = true;
        root.savedBrightness = -1;
        if (Shell.Brightness && Shell.Brightness.available) {
            let orig = Shell.Brightness.value;
            if (orig > 0) {
                root.savedBrightness = orig;
                let target = Math.max(5, Math.round(orig * 0.5));
                if (target < orig) Shell.Brightness.set(target);
            }
        }
    }

    function restoreLockedDim() {
        if (!root.lockedDimActive) return;
        root.lockedDimActive = false;
        if (root.savedBrightness >= 0 && Shell.Brightness && Shell.Brightness.available) {
            Shell.Brightness.set(Math.round(root.savedBrightness));
        }
        root.savedBrightness = -1;
    }

    function installHandlers(id) {
        if (root.originalHandlers || !id || !id.builtInActionHandlers) return;
        let handlers = id.builtInActionHandlers;
        let originals = {
            "dim": { "trigger": handlers.dim.trigger, "resume": handlers.dim.resume },
            "lock": { "trigger": handlers.lock.trigger, "resume": handlers.lock.resume },
            "dpms": { "trigger": handlers.dpms.trigger, "resume": handlers.dpms.resume },
            "suspend": { "trigger": handlers.suspend.trigger, "resume": handlers.suspend.resume }
        };
        root.originalHandlers = originals;

        handlers.dim.trigger = function(actionObj) {
            if (!root.valid(actionObj)) return;
            if (id.isLocked) {
                id.runCmd(actionObj.beforeCommand);
                root.startLockedDim();
                id.isDimmed = true;
                id.runCmd(actionObj.command);
            } else {
                originals.dim.trigger(actionObj);
            }
        };
        handlers.dim.resume = function(actionObj) {
            root.restoreLockedDim();
            originals.dim.resume(actionObj);
        };
        handlers.lock.trigger = function(actionObj) {
            if (!root.valid(actionObj)) return;
            originals.lock.trigger(actionObj);
        };
        handlers.lock.resume = function(actionObj) {
            originals.lock.resume(actionObj);
            root.restoreLockedDim();
        };
        handlers.dpms.trigger = function(actionObj) {
            if (!root.valid(actionObj)) return;
            originals.dpms.trigger(actionObj);
        };
        handlers.dpms.resume = originals.dpms.resume;
        handlers.suspend.trigger = function(actionObj) {
            if (!root.valid(actionObj)) return;
            originals.suspend.trigger(actionObj);
        };
        handlers.suspend.resume = originals.suspend.resume;
    }

    function restoreIdle(id) {
        root.cleaning = true;
        root.restoreLockedDim();
        if (!id) return;
        if (root.originalHandlers && id.builtInActionHandlers) {
            let handlers = id.builtInActionHandlers;
            for (let i = 0; i < root.actionOrder.length; i++) {
                let aid = root.actionOrder[i];
                let orig = root.originalHandlers[aid];
                if (!orig) continue;
                handlers[aid].trigger = orig.trigger;
                handlers[aid].resume = orig.resume;
            }
        }
        root.originalHandlers = null;
        try {
            let defs = root.defaultSettings();
            let cur = root.readRawIdle();
            let rawActs = (cur && cur.actions) ? cur.actions : {};
            let list = [];
            let keys = ["dim", "lock", "dpms", "suspend"];
            for (let i = 0; i < keys.length; i++) {
                let key = keys[i];
                let def = (defs.actions && defs.actions[key]) ? defs.actions[key] : {};
                list.push(rawActs[key] ? Object.assign({}, def, rawActs[key]) : Object.assign({}, def));
            }
            let customs = (cur && Array.isArray(cur.customActions)) ? cur.customActions : [];
            for (let j = 0; j < customs.length; j++) list.push(customs[j]);
            id.idleSettings = root.clone(cur && typeof cur === "object" ? cur : defs);
            id.allActions = list;
        } catch (e) {}
        try {
            if (root.plugin && typeof root.plugin.notify === "function") {
                root.plugin.notify(
                    root.t("disabled_notify_title", "Idle action order disabled"),
                    root.t("disabled_notify_body", "Restart Serpantinum to restore the stock Idle behavior, and check the Lock/Dim timeouts — the swapped values remain.")
                );
            }
        } catch (e) {}
    }

    // ---- Idle settings tab UI -------------------------------------------------

    function guideOpen() {
        let mw = Shell.ShellRouter ? Shell.ShellRouter.masterWindow : null;
        if (!mw) return false;
        return mw.currentActive === "guide" || mw.targetActive === "guide";
    }

    function findIdleTab(obj, depth) {
        if (!obj || depth > 30) return null;
        try {
            if (obj.isGuideTab === true && obj.actionIdsList !== undefined && typeof obj.getActionData === "function") return obj;
        } catch (e) {}
        let kids = null;
        try { kids = obj.children; } catch (e) {}
        if (!kids) return null;
        for (let i = 0; i < kids.length; i++) {
            let found = root.findIdleTab(kids[i], depth + 1);
            if (found) return found;
        }
        return null;
    }

    function tickTab() {
        if (root.cleaning) return;
        if (!root.guideOpen()) {
            root.idleTab = null;
            root.noticeItem = null;
            root.lastNoticeText = "";
            return;
        }
        let mw = Shell.ShellRouter ? Shell.ShellRouter.masterWindow : null;
        let guide = mw && mw.widgetCache ? mw.widgetCache["guide"] : null;
        if (!guide) return;
        let tab = root.findIdleTab(guide, 0);
        if (!tab) return;
        if (root.idleTab !== tab) {
            root.idleTab = tab;
            root.noticeItem = null;
            root.lastNoticeText = "";
        }
        root.reorderTab(tab);
        root.patchCards(tab);
        root.patchNotice(tab);
    }

    function syncTab() {
        if (!root.idleTab) return;
        root.reorderTab(root.idleTab);
        root.patchCards(root.idleTab);
        root.patchNotice(root.idleTab);
    }

    function reorderTab(tab) {
        if (!tab) return;
        let desired = root.actionOrder.slice();
        let settings = tab.idleSettings || {};
        let customs = (settings.customActions && Array.isArray(settings.customActions)) ? settings.customActions : [];
        for (let i = 0; i < customs.length; i++) {
            let cid = customs[i] && customs[i].id ? String(customs[i].id) : "";
            if (cid !== "" && desired.indexOf(cid) === -1) desired.push(cid);
        }
        let current = tab.actionIdsList || [];
        let same = current.length === desired.length;
        if (same) {
            for (let j = 0; j < desired.length; j++) {
                if (current[j] !== desired[j]) { same = false; break; }
            }
        }
        if (same) return;
        try { tab.actionIdsList = desired; } catch (e) {}
    }

    function collectDescendants(obj, depth, visitor) {
        if (!obj || depth > 30) return;
        try { visitor(obj); } catch (e) {}
        let kids = null;
        try { kids = obj.children; } catch (e) {}
        if (!kids) return;
        for (let i = 0; i < kids.length; i++) root.collectDescendants(kids[i], depth + 1, visitor);
    }

    function patchCards(tab) {
        if (!tab) return;
        let count = 0;
        root.collectDescendants(tab, 0, function(obj) {
            try {
                if (typeof obj.actId !== "string" || obj.actId === "") return;
                if (obj.actData === undefined || obj.isPipelineValid === undefined || obj.actTimeout === undefined) return;
                let act = (typeof tab.getActionData === "function") ? tab.getActionData(obj.actId) : obj.actData;
                let ok = root.valid(act || obj.actData);
                if (obj.isPipelineValid !== ok) obj.isPipelineValid = ok;
                count++;
            } catch (e) {}
        });
        root.tabCards = count;
    }

    function actionTitle(tab, id, fallback) {
        try {
            if (tab && typeof tab.getActionTitle === "function") {
                let title = tab.getActionTitle(null, id);
                if (title) return String(title);
            }
        } catch (e) {}
        return root.t("action_" + id, fallback);
    }

    function noticeText(tab) {
        let tpl = root.t("pipeline_notice", "Order: {lock} < {dim} < {dpms} < {suspend}. Actions violating this order are excluded.");
        return tpl
            .replace("{lock}", root.actionTitle(tab, "lock", "Lock Session"))
            .replace("{dim}", root.actionTitle(tab, "dim", "Dim Screen"))
            .replace("{dpms}", root.actionTitle(tab, "dpms", "Display Off (DPMS)"))
            .replace("{suspend}", root.actionTitle(tab, "suspend", "System Suspend"));
    }

    function shellNoticeText() {
        let fallback = "Order: Dim Screen < Lock Session < Display Off < Suspend. Actions violating this order are excluded.";
        try {
            if (Shell.I18n && Shell.I18n.t) return String(Shell.I18n.t("guide.idle.pipeline_notice", fallback));
        } catch (e) {}
        return fallback;
    }

    function patchNotice(tab) {
        if (!tab) return;
        let want = root.noticeText(tab);
        let stock = root.shellNoticeText();
        if (root.noticeItem) {
            try {
                let current = root.noticeItem.text;
                if (current === stock || current === root.lastNoticeText || current === want) {
                    if (current !== want) root.noticeItem.text = want;
                    root.lastNoticeText = want;
                    return;
                }
            } catch (e) {}
            root.noticeItem = null;
        }
        root.collectDescendants(tab, 0, function(obj) {
            try {
                if (typeof obj.text !== "string") return;
                if (obj.text === stock) {
                    if (obj.text !== want) obj.text = want;
                    root.noticeItem = obj;
                    root.lastNoticeText = want;
                }
            } catch (e) {}
        });
    }

    function restoreTab() {
        let tab = root.idleTab;
        if (!tab) return;
        try {
            let settings = tab.idleSettings || {};
            let stock = ["dim", "lock", "dpms", "suspend"];
            let customs = (settings.customActions && Array.isArray(settings.customActions)) ? settings.customActions : [];
            for (let i = 0; i < customs.length; i++) {
                if (customs[i] && customs[i].id) stock.push(customs[i].id);
            }
            tab.actionIdsList = stock;
            root.collectDescendants(tab, 0, function(obj) {
                try {
                    if (typeof obj.actId === "string" && obj.actId !== "" && obj.isPipelineValid !== undefined && obj.actData !== undefined) {
                        if (typeof tab.isActionPipelineValid === "function") obj.isPipelineValid = tab.isActionPipelineValid(obj.actData);
                    }
                } catch (e) {}
                try {
                    if (typeof obj.text === "string" && root.lastNoticeText !== "" && obj.text === root.lastNoticeText) {
                        obj.text = root.shellNoticeText();
                    }
                } catch (e) {}
            });
        } catch (e) {}
        root.idleTab = null;
        root.noticeItem = null;
        root.lastNoticeText = "";
    }

    Ipc {
        function status(): string {
            let id = Shell.ShellRouter ? Shell.ShellRouter.idleService : null;
            return JSON.stringify({
                idle: !!id,
                order: root.actionOrder,
                actions: id ? id.allActions.map(a => a.id) : [],
                cardCount: root.tabCards,
                lockedDimActive: root.lockedDimActive,
                migrated: root.migrationChecked,
                brightness: Shell.Brightness ? Shell.Brightness.value : -1,
                brightnessBackend: Shell.Brightness ? Shell.Brightness.backend : ""
            });
        }
    }

    Timer {
        id: bootTimer
        interval: 250
        repeat: true
        running: true
        onTriggered: {
            if (!root.hasShellSettings()) {
                root.logWarn("shell-settings permission is not granted; leaving Idle untouched");
                stop();
                return;
            }
            if (root.applyIdle()) stop();
        }
    }

    Timer {
        id: tabTimer
        interval: 350
        repeat: true
        running: true
        onTriggered: root.tickTab()
    }

    Connections {
        target: Shell.Config
        ignoreUnknownSignals: true
        function onRawSettingsChanged() { if (root.idle && root.hasShellSettings()) root.applyIdle(); }
        function onSettingsLoaded() { if (root.idle && root.hasShellSettings()) root.applyIdle(); }
    }

    Connections {
        target: root.idle
        ignoreUnknownSignals: true
        function onIsDimmedChanged() {
            if (root.idle && !root.idle.isDimmed) root.restoreLockedDim();
        }
        function onIsLockedChanged() {
            if (root.idle && !root.idle.isLocked) root.restoreLockedDim();
        }
    }

    Connections {
        target: root.idleTab
        ignoreUnknownSignals: true
        function onActionIdsListChanged() { if (!root.cleaning) root.reorderTab(root.idleTab); }
        function onIdleSettingsChanged() { if (!root.cleaning) root.reorderTab(root.idleTab); }
    }

    Component.onCompleted: {
        root.logInfo("idle order plugin starting");
    }

    Component.onDestruction: {
        root.restoreIdle(root.idle);
        root.restoreTab();
    }
}
