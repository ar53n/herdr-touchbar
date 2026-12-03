// Touch Bar: Herdr agents on the MacBook Touch Bar. This mod draws nothing in Herdr's window
// (it mounts as an empty floating block). It installs and runs helper/TouchBar.swift (using the
// prebuilt universal binary in bin/ when up to date, or compiling locally with swiftc) and
// writes the live agent list to data/touchbar/state.json. The helper displays a Control Strip
// button and main Touch Bar agent strip; tapping focuses an agent, long-pressing opens a menu.
import { View, div } from "gpui-kit";
import { agents, appHome, checking, exec, panes, readTextFile, spaces, terminals, window, writeTextFile } from "herdr";

const CHECK_MS = 500;
const RANK = { blocked: 4, done: 3, working: 2, idle: 1 };
const HELPER = "HerdrTouchBar.app/Contents/MacOS/HerdrTouchBar";
const SHOW = new Set(["herdr", "always", "tap"]);
const ACTIONS = new Set(["toggle", "always", "empty", "off"]);
const DEFAULTS = {
  show: "herdr",
  actions: "toggle",
  max_label: 22,
  show_icons: true,
  hide_idle: false,
  max_buttons: 0,
};

// Strip leading status/spinner glyphs and "N · " tab prefixes (e.g. from auto-title).
const clean = (s) => (s ?? "").replace(/^[^\p{L}\p{N}\p{Ps}\p{Pi}]+/u, "").replace(/^\d+\s*·\s*/u, "").trim();

const segmenter =
  typeof Intl !== "undefined" && Intl.Segmenter
    ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
    : null;

const graphemes = (s) => (segmenter ? [...segmenter.segment(s)].map((x) => x.segment) : [...s]);

// Truncate by grapheme clusters (or code points without Intl.Segmenter) so emoji surrogates never split.
const shorten = (s, max) => {
  const chars = graphemes(s);
  return chars.length > max ? `${chars.slice(0, max - 1).join("")}…` : s;
};

// Keep button labels short: pane name, else manual tab name, else agent title; fallback to space.
function label(agent, tabs, maxLabel) {
  const tab = tabs.get(agent.tab);
  const detail = clean(agent.pane_name || (tab?.named ? tab.name : agent.title));
  return shorten(detail || agent.space_name || agent.program?.name || agent.address, maxLabel);
}

// Disambiguate colliding labels with their tab number.
function distinct(list) {
  const count = {};
  for (const x of list) count[x.label] = (count[x.label] ?? 0) + 1;
  return list.map((x) => (count[x.label] > 1 ? { ...x, label: `${x.label} ${x.tab_index}` } : x));
}

function intSetting(raw, name, fallback, min, max) {
  if (raw == null) return fallback;
  if (typeof raw === "number" && Number.isInteger(raw) && raw >= min && raw <= max) return raw;
  console.warn(`touchbar: settings.${name} must be an integer between ${min} and ${max}`);
  return fallback;
}

function boolSetting(raw, name, fallback) {
  if (raw == null) return fallback;
  if (typeof raw === "boolean") return raw;
  console.warn(`touchbar: settings.${name} must be a boolean`);
  return fallback;
}

class TouchBar extends View {
  init(_props, cx) {
    if (checking()) return;
    this.born = Date.now();
    // On app start mods are created before the OS window, so window() is still null here.
    // Wait for it instead of giving up: otherwise the helper starts only after a mod reload.
    if (!this.tryStart(cx)) {
      this.waiting = cx.timer.every(CHECK_MS, (tick) => {
        if (this.tryStart(tick)) this.waiting?.cancel();
      });
    }
  }

  // Starts once the platform is known. True when nothing is left to wait for.
  tryStart(cx) {
    if (this.started) return true;
    const platform = window()?.platform;
    if (!platform) return false;
    this.started = true;
    if (platform !== "macos") return true;
    this.start(cx);
    return true;
  }

  // Appends a line to data/touchbar/mod.log: console output of mods is not visible anywhere.
  log(line) {
    return exec("sh", ["-c", 'printf "%s %s\\n" "$(date "+%F %T")" "$2" >> "$1"', "sh", `${this.data}/mod.log`, line]);
  }

  start(cx) {
    this.data = `${appHome()}/data/touchbar`;
    this.state = `${this.data}/state.json`;
    this.owner = `${this.data}/owner`;
    // Instance token: only the copy whose token is in `owner` launches or stops the helper.
    this.token = `${Date.now()}-${Math.random().toString(36).slice(2)}`;
    this.settings = { ...DEFAULTS };
    this.written = undefined;
    cx.spawn(async () => {
      // Atomically claim ownership and publish initial state before starting the helper.
      await exec("sh", [
        "-c",
        'mkdir -p "$1" && tmp="$3.$$" && printf %s "$2" > "$tmp" && mv -f "$tmp" "$3"',
        "sh",
        this.data,
        this.token,
        this.owner,
      ]);
      this.settings = await this.readSettings();
      this.written = await readTextFile(this.state);
      await this.publish();
      const r = await exec(
        "sh",
        [`${appHome()}/mods/touchbar/helper/start.sh`, `${appHome()}/mods/touchbar/helper/TouchBar.swift`, this.data, this.state, this.token],
        { timeout: 180000 },
      );
      const waited = Math.round((Date.now() - this.born) / 1000);
      const said = (r.stderr || r.stdout || "").trim().replace(/\s+/g, " ");
      await this.log(`helper start: exit ${r.code}, window waited ${waited}s${said ? `: ${said}` : ""}`);
      if (r.code !== 0) console.warn(`touchbar: helper: ${said}`);
    });
    cx.timer.every(CHECK_MS, () => {
      this.publish();
    });
  }

  // Agents excluding unpinned sub-agents: pinned first in stable order, then by urgency.
  snapshot() {
    const { show, actions, max_label, show_icons, hide_idle, max_buttons } = this.settings;
    const subAgents = new Set(terminals().filter((t) => t?.parent).map((t) => t.address));
    const tabs = new Map(spaces().flatMap((s) => s.tabs).map((t) => [t.id, t]));
    const paneById = new Map(panes().map((p) => [p.pane, p]));
    let sorted = agents()
      .filter((a) => (a.pinned || !subAgents.has(a.address)) && (!hide_idle || a.status !== "idle"))
      .map((a, i) => ({ a, i }))
      .sort((x, y) => {
        const pin = Number(!!y.a.pinned) - Number(!!x.a.pinned);
        if (pin !== 0) return pin;
        // Keep pinned agents in stable order so buttons don't jump as statuses change.
        if (x.a.pinned) return x.i - y.i;
        return (RANK[y.a.status] ?? 0) - (RANK[x.a.status] ?? 0) || x.i - y.i;
      });
    if (max_buttons > 0) sorted = sorted.slice(0, max_buttons);
    const list = distinct(
      sorted.map(({ a }) => {
        const pane = paneById.get(a.pane);
        return {
          address: a.address,
          label: label(a, tabs, max_label),
          status: a.status,
          focused: a.focused,
          pinned: !!a.pinned,
          space: a.space,
          folder: pane?.cwd ?? null,
          has_pane: !!pane,
          icon: show_icons && a.program?.icon ? `${appHome()}/${a.program.icon}` : null,
          tint: !!a.program?.tint,
          tab_index: a.tab_index,
        };
      }),
    ).map(({ tab_index, ...x }) => x);
    return JSON.stringify({ show, actions, show_icons, agents: list });
  }

  // Settings from mod.json (edited by hand or via Mod Settings).
  // Saving mod.json reloads the mod, so reading once in init is sufficient.
  async readSettings() {
    try {
      const raw = JSON.parse(await readTextFile(`${appHome()}/mods/touchbar/mod.json`))?.settings ?? {};
      let show = DEFAULTS.show;
      if (raw.show != null) {
        if (SHOW.has(raw.show)) show = raw.show;
        else console.warn(`touchbar: settings.show must be one of ${[...SHOW].join(", ")}`);
      }
      let actions = DEFAULTS.actions;
      if (raw.actions != null) {
        if (ACTIONS.has(raw.actions)) actions = raw.actions;
        else console.warn(`touchbar: settings.actions must be one of ${[...ACTIONS].join(", ")}`);
      }
      return {
        show,
        actions,
        max_label: intSetting(raw.max_label, "max_label", DEFAULTS.max_label, 4, 60),
        show_icons: boolSetting(raw.show_icons, "show_icons", DEFAULTS.show_icons),
        hide_idle: boolSetting(raw.hide_idle, "hide_idle", DEFAULTS.hide_idle),
        max_buttons: intSetting(raw.max_buttons, "max_buttons", DEFAULTS.max_buttons, 0, 50),
      };
    } catch {
      return { ...DEFAULTS };
    }
  }

  async publish() {
    if (this.written === undefined || this.writing) return;
    const text = this.snapshot();
    if (text === this.written) return;
    this.writing = true;
    try {
      await writeTextFile(this.state, text, this.written);
      this.written = text;
    } catch {
      // External modification: re-read and publish on the next tick.
      this.written = await readTextFile(this.state);
    } finally {
      this.writing = false;
    }
  }

  // Clear owner (preventing an in-flight build from launching) and stop the helper,
  // but only if owner still belongs to this copy.
  async close() {
    if (!this.token) return;
    await exec("sh", [
      "-c",
      '[ "$(cat "$1" 2>/dev/null)" = "$2" ] || exit 0; rm -f "$1"; pkill -f "$3"',
      "sh",
      this.owner,
      this.token,
      `${this.data}/${HELPER}`,
    ]);
  }

  render() {
    return div();
  }
}

export default TouchBar;
