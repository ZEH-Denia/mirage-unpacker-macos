import { useEffect } from "react"
import { GlassButton } from "./.reference/src/components/liquid-glass/glass-button"
import { GlassSelect } from "./.reference/src/components/liquid-glass/glass-select"
import { GlassTabs } from "./.reference/src/components/liquid-glass/glass-tabs"
import { Switch } from "./.reference/src/components/liquid-glass/controls/Switch"

const accessDetails = [
  ["素材目录与壁纸包", "PKD 会读取你选择的壁纸和预览图。有些壁纸会引用其他文件，PKD 也会读取这些文件。"],
  ["导出目录与临时文件", "PKD 在选定的目录保存产物，并读取已有文件名、图片信息和占用空间，用于重名处理、预览和存储管理。图片导出会使用临时目录。"],
  ["本机记录", "PKD 在本机保存设置、导出历史、缓存和任务日志。原始壁纸文件只读，素材在本机处理。"],
]

function PreferenceRow({ row, firstRun, send }) {
  const set = value => {
    if (value !== null) send(firstRun ? "firstRunSet" : "prefSet", { key: row.id, value })
  }
  const folder = intent => send(firstRun ? "firstRunFolder" : "prefFolder", { key: row.id, intent })
  let content

  switch (row.kind) {
    case "radio":
      content = <div className="pref-options" role="radiogroup" aria-label={row.title}>
        {row.options.map(option => <label key={option.value}>
          <input type="radio" name={row.id} value={option.value}
            checked={row.value === option.value} onChange={() => set(option.value)}/>
          <span>{option.label}</span>
        </label>)}
      </div>
      break
    case "tabs":
      content = <>
        <span className="pref-row-title" aria-hidden="true">{row.title}</span>
        <GlassTabs aria-label={row.title} size="sm"
          options={row.options} value={row.value} onValueChange={set}/>
      </>
      break
    case "select":
      content = <>
        <span className="pref-row-title" aria-hidden="true">{row.title}</span>
        <GlassSelect className="pref-select" label={row.title} options={row.options}
          value={row.value} menuWidth={184} staticPointerLight onValueChange={set}/>
      </>
      break
    case "toggle":
      content = <div className="pref-switch">
        <Switch label={row.title} labelSide="left" size="sm"
          color={getComputedStyle(document.documentElement).getPropertyValue("--action-blue").trim()}
          disabled={row.disabled} checked={row.checked} onChange={set}/>
      </div>
      break
    case "count":
      content = <>
        <span className="pref-row-title">{row.title}</span>
        <div className="pref-stepper" aria-label={row.title} role="group">
          <GlassButton className="compact-square-control" size="sm" aria-label="减少同时任务数"
            disabled={row.count <= 1} onClick={() => set(row.count - 1)}>−</GlassButton>
          <span className="pref-step-value" aria-live="polite">{row.count}</span>
          <GlassButton className="compact-square-control" size="sm" aria-label="增加同时任务数"
            disabled={row.count >= 2} onClick={() => set(row.count + 1)}>+</GlassButton>
        </div>
      </>
      break
    case "folder":
      content = <>
        <div className="pref-folder-label">
          <span className="pref-row-title">{row.title}</span>
          <span className="pref-folder-name" title={row.value}>{row.value}</span>
        </div>
        <div className="pref-actions">
          <GlassButton className="compact-pill" size="sm" aria-label={`选择${row.title}`}
            onClick={() => folder("choose")}>选择…</GlassButton>
          {row.folderAction && <GlassButton className="compact-pill" size="sm"
            aria-label={`${row.folderAction === "restore" ? "恢复默认" : "打开"}${row.title}`}
            onClick={() => folder(row.folderAction)}>{row.folderAction === "restore" ? "恢复默认" : "打开"}</GlassButton>}
        </div>
      </>
      break
    case "status":
      content = <>
        <span className="pref-row-title">{row.title}</span>
        <span className="pref-status" role="status">
          {row.tone && <span className="pref-status-dot" data-tone={row.tone} aria-hidden="true"/>}
          {row.value}
        </span>
      </>
      break
    case "action":
      content = <div className="pref-actions-row">
        <GlassButton className="compact-pill" size="sm" disabled={row.disabled}
          onClick={() => send(row.id)}>{row.title}</GlassButton>
      </div>
      break
    case "note":
      return <p className="pref-row pref-note" role={row.tone === "warning" ? "alert" : undefined}>{row.title}</p>
    default:
      return null
  }
  return <div className="pref-row">
    <div className="pref-row-body">{content}</div>
    {row.hint && <p className="pref-hint">{row.hint}</p>}
  </div>
}

function Sections({ sections, firstRun = false, send }) {
  return <div className="pref-sections">
    {sections.map(section => <section className="pref-section" key={section.id} aria-labelledby={`prefs-${section.id}`}>
      <h2 id={`prefs-${section.id}`}>{section.title}</h2>
      <div className="pref-section-body">
        {section.rows.map(row => <PreferenceRow key={row.id} row={row} firstRun={firstRun} send={send}/>)}
      </div>
    </section>)}
  </div>
}

function FirstRun({ state, send }) {
  const setup = state.step === "setup"
  const back = setup ? "firstRunBack" : "firstRunDecline"
  useEffect(() => {
    const onKey = event => {
      if (event.defaultPrevented || event.repeat || event.isComposing || event.metaKey || event.altKey || event.ctrlKey) return
      if (document.querySelector('[role="combobox"][aria-expanded="true"]')) return
      if (event.key === "Escape") {
        event.preventDefault()
        send(back)
      } else if (event.key === "Enter" && !event.target?.closest?.('button, input, select, [role="radio"]')) {
        event.preventDefault()
        send("firstRunAdvance")
      }
    }
    window.addEventListener("keydown", onKey)
    return () => window.removeEventListener("keydown", onKey)
  }, [back, send])

  return <main className="prefs-workspace prefs-first-run" aria-labelledby="prefs-title">
    <div className="prefs-scroll">
      <header className="prefs-heading">
        <h1 id="prefs-title">{setup ? "选择导出方式" : "开始使用 PKD"}</h1>
        <p>{setup ? "可以在设置里随时修改这些选择。" : "请先了解 PKD 需要访问的本机文件。"}</p>
      </header>
      {setup ? <Sections sections={state.firstRun} firstRun send={send}/> :
        <div className="pref-section-body prefs-access">
          {accessDetails.map(([title, description]) => <section key={title}>
            <h2>{title}</h2>
            <p>{description}</p>
          </section>)}
        </div>}
    </div>
    <footer className="prefs-footer">
      <GlassButton size="sm" onClick={() => send(back)}>{setup ? "返回" : "不同意并退出"}</GlassButton>
      <GlassButton size="sm" className="primary-action" material="tinted"
        onClick={() => send("firstRunAdvance")}>{setup ? "完成并打开素材库" : "同意并继续"}</GlassButton>
    </footer>
  </main>
}

export default function PreferencesWorkspace({ state, surface, send }) {
  if (!state) return null
  if (surface === "firstRun") return state.ready ? null : <FirstRun state={state} send={send}/>
  return <main className="prefs-workspace prefs-settings" aria-labelledby="prefs-title">
    <header className="prefs-heading">
      <h1 id="prefs-title">设置</h1>
    </header>
    <div className="prefs-scroll" role="region" aria-label="设置选项" tabIndex={0}>
      {state.ready ? <Sections sections={state.settings} send={send}/> :
        <div className="pref-section-body prefs-access"><p>请先在主窗口完成首次设置。</p></div>}
    </div>
  </main>
}
