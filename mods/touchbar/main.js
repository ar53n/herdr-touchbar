// Touch Bar: агенты Herdr на Touch Bar MacBook. Мод ничего не рисует в окне (в layout он
// пустой плавающий блок). Он собирает и запускает нативный хелпер helper/TouchBar.swift
// и пишет ему список агентов в data/touchbar/state.json. Хелпер показывает кнопку в
// Control Strip и ленту агентов; нажатие на агента открывает его, долгое нажатие — меню.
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

// Убирает то, что агент ставит перед заголовком: значок статуса или спиннер (как в моде agents),
// и номер вкладки «2 · », который ставит auto-title.
const clean = (s) => (s ?? "").replace(/^[^\p{L}\p{N}\p{Ps}\p{Pi}]+/u, "").replace(/^\d+\s*·\s*/u, "").trim();

const segmenter =
  typeof Intl !== "undefined" && Intl.Segmenter
    ? new Intl.Segmenter(undefined, { granularity: "grapheme" })
    : null;

const graphemes = (s) => (segmenter ? [...segmenter.segment(s)].map((x) => x.segment) : [...s]);

// Режем по графемам (или code points без Intl.Segmenter), чтобы не разрывать суррогатные пары эмодзи.
const shorten = (s, max) => {
  const chars = graphemes(s);
  return chars.length > max ? `${chars.slice(0, max - 1).join("")}…` : s;
};

// Подпись кнопки должна быть короткой: имя панели, имя вкладки, если его дали вручную,
// иначе заголовок агента; без них — пространство.
function label(agent, tabs, maxLabel) {
  const tab = tabs.get(agent.tab);
  const detail = clean(agent.pane_name || (tab?.named ? tab.name : agent.title));
  return shorten(detail || agent.space_name || agent.program?.name || agent.address, maxLabel);
}

// Одинаковые подписи различаем номером вкладки.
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
    if (checking() || window()?.platform !== "macos") return;
    this.data = `${appHome()}/data/touchbar`;
    this.state = `${this.data}/state.json`;
    this.owner = `${this.data}/owner`;
    // Метка этой копии: хелпер запускает и останавливает только копия, чья метка в owner.
    this.token = `${Date.now()}-${Math.random().toString(36).slice(2)}`;
    this.settings = { ...DEFAULTS };
    this.written = undefined;
    cx.spawn(async () => {
      // Сначала атомарно пишем owner и состояние, чтобы хелпер сразу показал агентов.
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
      if (r.code !== 0) console.warn(`touchbar: helper: ${r.stderr || r.stdout}`);
    });
    cx.timer.every(CHECK_MS, () => {
      this.publish();
    });
  }

  // Агенты без саб-агентов (за них говорит родитель, если саб-агент не закреплён):
  // закреплённые первыми в стабильном порядке, остальные по срочности.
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
        // Закреплённые сохраняют свой порядок, чтобы кнопки не прыгали при смене статуса.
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

  // Настройки в mod.json (редактируются вручную или через Mod Settings).
  // Сохранение mod.json перезагружает мод, поэтому читать их один раз в init достаточно.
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
      // Файл изменили снаружи: перечитываем, запишем на следующем шаге.
      this.written = await readTextFile(this.state);
    } finally {
      this.writing = false;
    }
  }

  // Стирает owner (сборка, если идёт, тогда не запустит хелпер) и останавливает хелпер,
  // но только если owner ещё наш: новая копия мода уже могла записать свою метку.
  async close() {
    if (checking() || window()?.platform !== "macos") return;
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
