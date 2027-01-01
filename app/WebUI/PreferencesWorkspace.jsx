import { useEffect, useState } from "react"
import { GlassButton } from "./.reference/src/components/liquid-glass/glass-button"

const accessDetails = [
  ["素材目录与壁纸包", "PKD 会读取你选择的壁纸和预览图。有些壁纸会引用其他文件，PKD 也会读取这些文件。"],
  ["导出目录与临时文件", "PKD 在选定的目录保存产物，并读取已有文件名、图片信息和占用空间，用于重名处理、预览和存储管理。图片导出会使用临时目录。"],
  ["本机记录", "PKD 在本机保存设置、导出历史、缓存和任务日志。原始壁纸文件只读，素材在本机处理。"],
]

function PreferenceRow({ row, firstRun, send }) {
  // A second click can arrive before the native snapshot acknowledges the first.
  // Keep the local selection responsive, then reconcile with the persisted value.
  const saved = row.kind === "toggle" ? row.checked : row.kind === "count" ? row.count : row.value
  const [pending, setPending] = useState(null)
  const current = pending ?? saved
  useEffect(() => {
    if (pending == null) return
    if (saved === pending) { setPending(null); return }
    const timer = setTimeout(() => setPending(null), 1100)
    return () => clearTimeout(timer)
  }, [saved, pending])
  const set = value => {
    if (value === null) return
    setPending(value)
    send(firstRun ? "firstRunSet" : "prefSet", { key: row.id, value })
  }
  const folder = intent => send(firstRun ? "firstRunFolder" : "prefFolder", { key: row.id, intent })
  let content

  switch (row.kind) {
    case "radio":
      content = <div className="pref-options" role="radiogroup" aria-label={row.title}>
        {row.options.map(option => <label key={option.value}>
          <input type="radio" name={row.id} value={option.value}
            checked={current === option.value} onChange={() => set(option.value)}/>
          <span>{option.label}</span>
        </label>)}
      </div>
      break
    case "tabs":
      content = <>
        <span className="pref-row-title" aria-hidden="true">{row.title}</span>
        <div className="pref-segments" role="radiogroup" aria-label={row.title}>
          {row.options.map(option => <label key={option.value}>
            <input type="radio" name={row.id} value={option.value} disabled={row.disabled}
              checked={current === option.value} onChange={() => set(option.value)}/>
            <span>{option.label}</span>
          </label>)}
        </div>
      </>
      break
    case "select":
      content = <label className="pref-selection">
        <span className="pref-row-title">{row.title}</span>
        <select value={current} disabled={row.disabled} onChange={e => set(e.target.value)}>
          {row.options.map(option => <option key={option.value} value={option.value}>{option.label}</option>)}
        </select>
      </label>
      break
    case "toggle":
      content = <label className="pref-switch">
        <span className="pref-row-title">{row.title}</span>
        <input name={row.id} type="checkbox" role="switch" disabled={row.disabled}
          checked={current} onChange={e => set(e.target.checked)}/>
      </label>
      break
    case "management":
      content = <>
        <div className="pref-folder-label">
          <span className="pref-row-title">主素材库</span>
          <span className="pref-folder-name" title={row.value}>{row.value}</span>
        </div>
        <GlassButton className="compact-pill" size="sm" disabled={row.disabled} onClick={() => send(row.id)}>{row.title}</GlassButton>
      </>
      break
    case "count":
      content = <>
        <span className="pref-row-title">{row.title}</span>
        <div className="pref-stepper" aria-label={row.title} role="group">
          <GlassButton className="compact-square-control" size="sm" aria-label="减少同时任务数"
            disabled={current <= 1} onClick={() => set(current - 1)}>−</GlassButton>
          <span className="pref-step-value" aria-live="polite">{current}</span>
          <GlassButton className="compact-square-control" size="sm" aria-label="增加同时任务数"
            disabled={current >= 2} onClick={() => set(current + 1)}>+</GlassButton>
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
          {row.folderAction === "open" && <GlassButton className="compact-pill" size="sm"
            aria-label={`打开${row.title}`} onClick={() => folder("open")}>打开</GlassButton>}
        </div>
      </>
      break
    case "action":
      content = <div className="pref-actions-row">
        <GlassButton className="compact-pill" size="sm" disabled={row.disabled}
          onClick={() => send(row.id)}>{row.title}</GlassButton>
      </div>
      break
    case "note":
      return <p className="pref-row pref-note" role="alert">{row.title}</p>
    default:
      return null
  }
  return <div className="pref-row" data-setting={row.id}>
    <div className="pref-row-body">{content}</div>
    {row.hint && <p className="pref-hint">{row.hint}</p>}
  </div>
}

function Sections({ sections, firstRun = false, send }) {
  return <div className="pref-sections">
    {sections.map(section => {
      const body = <div className="pref-section-body">
        {section.rows.map(row => <PreferenceRow key={row.id} row={row} firstRun={firstRun} send={send}/>)}
      </div>
      if (section.disclosureSummary) {
        return <details key={section.id} className="pref-disclosure" data-section={section.id}>
          <summary><strong>{section.title}</strong><span>{section.disclosureSummary}</span></summary>
          {body}
        </details>
      }
      return <section className="pref-section" key={section.id} aria-labelledby={`prefs-${section.id}`}>
        <h2 id={`prefs-${section.id}`}>{section.title}</h2>
        {body}
      </section>
    })}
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
