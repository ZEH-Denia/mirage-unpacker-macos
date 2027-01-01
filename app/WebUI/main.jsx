import { memo, useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react"
import { createRoot } from "react-dom/client"
import { GlassButton } from "./.reference/src/components/liquid-glass/glass-button"
import { GlassActionButton } from "./.reference/src/components/liquid-glass/glass-action-button"
import { GlassCard } from "./.reference/src/components/liquid-glass/glass-card"
import { GlassSearch } from "./.reference/src/components/liquid-glass/glass-search"
import { GlassSelect } from "./.reference/src/components/liquid-glass/glass-select"
import { GlassTabs } from "./.reference/src/components/liquid-glass/glass-tabs"
import {
  GlassMenu, GlassMenuContent, GlassMenuItem, GlassMenuSeparator,
  GlassMenuSub, GlassMenuSubContent, GlassMenuSubTrigger, GlassMenuTrigger,
} from "./.reference/src/components/liquid-glass/glass-menu"
import { GlassDialog, GlassDialogClose, GlassDialogContent, GlassDialogDescription, GlassDialogFooter, GlassDialogTitle } from "./.reference/src/components/liquid-glass/glass-dialog"
import OperationsWorkspace from "./OperationsWorkspace"
import PreferencesWorkspace from "./PreferencesWorkspace"
import { DetailsWorkspace, ResultsWorkspace } from "./ResultsWorkspace"

const iconPaths = {
  preview: "M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12ZM15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0Z",
  sources: "M4 4v16m5-16v16m4-14 5 14M3 7h2m3 9h2m5-5 2-.7",
  grid: "M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z",
  download: "M12 3v12m-5-5 5 5 5-5M4 16v4h16v-4",
  package: "m3 7 9-4 9 4v10l-9 4-9-4V7Zm0 0 9 4 9-4M12 11v10",
  star: "m12 3 2.8 5.7 6.2.9-4.5 4.4 1.1 6.2-5.6-3-5.6 3 1.1-6.2L3 9.6l6.2-.9L12 3Z",
  clock: "M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0ZM12 6v6l4 2",
  queue: "M5 5h14l3 10v4H2v-4L5 5Zm-3 10h6l1 2h6l1-2h6",
  drive: "M5 5h14l3 10v4H2v-4L5 5ZM2 15h20m-5 2h1",
  folder: "M3 6h7l2 3h9v10H3V6Z",
  refresh: "M20 10a8 8 0 1 0-1 7m1-13v6h-6",
  settings: "M5 5h14M5 12h14M5 19h14M9 3v4m6 3v4m-5 3v4",
  sidebar: "M3 4h18v16H3zM15 4v16",
  picture: "M3 4h18v16H3zM3 16l6-6 6 6 3-3 3 3M15 8h2",
  check: "m5 12 5 5L20 7",
  circle: "M12 4a8 8 0 1 0 0 16 8 8 0 1 0 0-16Z",
  close: "m6 6 12 12m0-12L6 18",
  more: "M5 12h.01m7 0h.01m7 0h.01",
}

function Icon({ name }) {
  return <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" strokeLinecap="round" strokeLinejoin="round"><path d={iconPaths[name]}/></svg>
}

const send = (action, payload = {}) => window.webkit?.messageHandlers.pkd?.postMessage({ action, ...payload })
const filters = { all: "grid", extractable: "package", notExtracted: "package", extracted: "check", favorites: "star", recent: "clock" }
const empty = { route: "library", items: [], selected: [], filters: [], sorts: [], jobs: [], filter: "all", xray: false, sidebar: true, showThumbnails: true }
const surface = window.pkdSurface || "workspace"
const modes = [
  ["full", "完整解包"], ["composite", "仅导出整图"], ["layers", "仅导出散件"], ["both", "导出整图和散件"],
]

const thumbnailCache = new Map()
const pendingThumbnails = new Map()
const thumbnailListeners = new Map()
let thumbnailRevision = 0
const thumbLimit = 220

function requestThumbnail(id, inspector) {
  if (thumbnailCache.has(id) || pendingThumbnails.get(id) === true
    || (pendingThumbnails.has(id) && !inspector)) return
  pendingThumbnails.set(id, inspector)
  send("thumbnail", { id, inspector })
}

function receiveThumbnails(batch) {
  for (const { id, data, revision } of batch) {
    if (revision !== thumbnailRevision) continue
    pendingThumbnails.delete(id)
    if (!data) continue
    thumbnailCache.delete(id)
    thumbnailCache.set(id, data)
    thumbnailListeners.get(id)?.forEach(listener => listener())
  }
  if (thumbnailCache.size > thumbLimit) {
    for (const id of thumbnailCache.keys()) {
      if (!thumbnailListeners.has(id)) thumbnailCache.delete(id)
      if (thumbnailCache.size <= thumbLimit) break
    }
  }
}

function useThumbnail(id, inspector = false, revision = thumbnailRevision) {
  const subscribe = useCallback(listener => {
    if (!id) return () => {}
    const listeners = thumbnailListeners.get(id) ?? new Set()
    listeners.add(listener)
    thumbnailListeners.set(id, listeners)
    return () => {
      listeners.delete(listener)
      if (!listeners.size) thumbnailListeners.delete(id)
    }
  }, [id])
  const getSnapshot = useCallback(() => thumbnailCache.get(id), [id])
  const image = useSyncExternalStore(subscribe, getSnapshot)
  useEffect(() => {
    if (id) requestThumbnail(id, inspector)
  }, [id, inspector, revision])
  return image
}

const cardObservers = new WeakMap()
let viewportObserver

function observeCard(card, onVisibility) {
  viewportObserver ??= new IntersectionObserver(entries => {
    for (const entry of entries) cardObservers.get(entry.target)?.(entry.isIntersecting)
  }, { root: card.closest(".library-scroll"), rootMargin: "200px 0px" })
  cardObservers.set(card, onVisibility)
  viewportObserver.observe(card)
  return () => {
    viewportObserver.unobserve(card)
    cardObservers.delete(card)
  }
}

function PreviewPlaceholder() {
  return <span className="image-placeholder"><Icon name="picture"/></span>
}

function PreviewImage({ id }) {
  const image = useThumbnail(id)
  return image
    ? <img className="wallpaper-image" src={image} alt="" draggable="false"/>
    : <PreviewPlaceholder/>
}

const WallpaperCard = memo(function WallpaperCard({ item, selected, multiSelecting, deferOffscreen, eager, showThumbnails, onContext }) {
  const ref = useRef(null)
  const [nearViewport, setNearViewport] = useState(null)
  const [focused, setFocused] = useState(false)
  const showGlass = !deferOffscreen || (nearViewport ?? eager) || focused
  useEffect(() => {
    if (deferOffscreen && ref.current) return observeCard(ref.current, setNearViewport)
  }, [deferOffscreen])
  const content = <>
    <span className="wallpaper-preview">
      {showGlass && (showThumbnails ? <PreviewImage id={item.id}/> : <PreviewPlaceholder/>)}
      {showGlass && (selected || multiSelecting) &&
        <span className={`selected-mark${selected ? "" : " is-unselected"}`}><Icon name={selected ? "check" : "circle"}/></span>}
    </span>
    <span className="wallpaper-label">
      <strong>{item.title}</strong>
      <span>{item.subtitle || item.kind}{item.xray ? " · X-Ray" : ""}</span>
    </span>
  </>
  return <button ref={ref} className="wallpaper-card" title={item.title} data-glass-pointer-area="" aria-pressed={selected}
    onFocus={() => setFocused(true)} onBlur={() => setFocused(false)}
    onClick={event => send("select", {
      id: item.id, extend: event.metaKey || event.ctrlKey, range: event.shiftKey, fromGrid: true, clickCount: event.detail,
    })}
    onDoubleClick={() => { if (item.canExtract) send("exportItem", { id: item.id, select: true, doubleClick: true }) }}
    onContextMenu={event => {
      event.preventDefault()
      const bounds = event.currentTarget.getBoundingClientRect()
      onContext({ item, x: event.clientX || bounds.left, y: event.clientY || bounds.top })
    }}>
    {showGlass
      ? <GlassCard as="span" className="card-surface" interactive trigger=".wallpaper-card">{content}</GlassCard>
      : <span className="card-surface rounded-[28px] border border-transparent bg-white/85 dark:border-white/45 dark:bg-[#282828]/[.62]">{content}</span>}
  </button>
})

const WallpaperGrid = memo(function WallpaperGrid({ items, selected, multiSelecting, compact, showThumbnails, onContext }) {
  const itemsSelected = new Set(selected)
  const deferOffscreen = items.length > 48 && typeof IntersectionObserver === "function"
  return <div data-glass-snapshot-grid="" className={`wallpaper-grid ${compact ? "is-compact" : ""}`}>
    {items.map((item, index) => <WallpaperCard key={item.id} item={item} selected={itemsSelected.has(item.id)}
      multiSelecting={multiSelecting} deferOffscreen={deferOffscreen} eager={index < 12} showThumbnails={showThumbnails} onContext={onContext}/>)}
  </div>
})

function reconcileItems(previous, incoming) {
  const previousByID = new Map(previous.map(item => [item.id, item]))
  return incoming.map(item => {
    const old = previousByID.get(item.id)
    return old && Object.keys(item).length === Object.keys(old).length
      && Object.keys(item).every(key => old[key] === item[key]) ? old : item
  })
}

function Sidebar({ state }) {
  return <aside className="sidebar" aria-label="侧栏">
    <div className="app-name"><Icon name="package"/><span>PKD 解包器</span></div>
    <nav aria-label="素材库">
      <h2>素材库</h2>
      {state.filters.map(({ id, label, count }) =>
        <button key={id} className="sidebar-entry" aria-current={state.route === "library" && id === state.filter ? "page" : undefined} onClick={() => send("filter", { value: id })}>
          <Icon name={filters[id] || "grid"}/><span>{label}</span>
          {count != null && <small>{count}</small>}
        </button>
      )}
      <h2>任务</h2>
      <button className="sidebar-entry" aria-current={state.route === "queue" ? "page" : undefined} onClick={() => send("queue")}>
        <Icon name="queue"/><span>队列</span>{state.queueCount > 0 && <small>{state.queueCount}</small>}
      </button>
      <button className="sidebar-entry" aria-current={state.route === "storage" ? "page" : undefined} onClick={() => send("storage")}><Icon name="drive"/><span>存储</span></button>
    </nav>
    <button className="sidebar-entry sidebar-settings" onClick={() => send("settings")}><Icon name="settings"/><span>设置</span></button>
  </aside>
}

function NavigationMenu({ state }) {
  return <div className="compact-navigation"><GlassMenu>
    <GlassMenuTrigger className="compact-square-control" aria-label="导航"><Icon name="sidebar"/></GlassMenuTrigger>
    <GlassMenuContent>
      {state.filters.map(({ id, label }) => <GlassMenuItem key={id} onSelect={() => send("filter", { value: id })}>{label}</GlassMenuItem>)}
      <GlassMenuItem onSelect={() => send("queue")}>队列</GlassMenuItem>
      <GlassMenuItem onSelect={() => send("storage")}>存储</GlassMenuItem>
      <GlassMenuItem onSelect={() => send("settings")}>设置</GlassMenuItem>
      <GlassMenuItem onSelect={() => send("sidebar")}>显示侧栏</GlassMenuItem>
    </GlassMenuContent>
  </GlassMenu></div>
}

function CardMenu({ context, onClose }) {
  if (!context) return null
  const { item, x, y } = context
  const act = (action, payload = {}) => send(action, { ...payload, id: item.id })
  return <div className="card-menu-anchor" style={{ left: x, top: y }}>
    <GlassMenu open onOpenChange={open => { if (!open) onClose() }}>
      <GlassMenuTrigger aria-label={item.title} className="!h-1 !w-1 !min-w-0 !p-0 opacity-0"/>
      <GlassMenuContent className="wallpaper-menu" sideOffset={4}>
        <GlassMenuItem disabled={!item.canExtract} onSelect={() => act("previewPackage")}>预览包内容…</GlassMenuItem>
        <GlassMenuItem onSelect={() => act("favorite")}>{item.favorite ? "取消收藏" : "收藏"}</GlassMenuItem>
        {item.id.startsWith("local-") && <GlassMenuItem onSelect={() => act("removeImported")}>移出临时素材</GlassMenuItem>}
        <GlassMenuItem disabled={!item.canExtract} onSelect={() => act("exportItem", { select: true })}>按默认方式导出</GlassMenuItem>
        {item.hasResult && <GlassMenuItem onSelect={() => act("openOutput")}>打开保存文件夹</GlassMenuItem>}
        <GlassMenuItem onSelect={() => act("reveal")}>在 Finder 中显示</GlassMenuItem>
      </GlassMenuContent>
    </GlassMenu>
  </div>
}

function WorkspaceDialogs({ state, item }) {
  const confirmation = state.confirmation
  const notice = state.notice
  return <>
    <GlassDialog alert open={!!confirmation} onOpenChange={(open, details) => {
      if (!open) send(details?.returnValue === "confirm" ? "confirmExport" : "cancelExport")
    }}>
      <GlassDialogContent className="workspace-dialog">
        <GlassDialogTitle>{confirmation?.title || "确认操作"}</GlassDialogTitle>
        <GlassDialogDescription className="whitespace-pre-line">{confirmation?.message}</GlassDialogDescription>
        <GlassDialogFooter>
          <GlassDialogClose>取消</GlassDialogClose>
          <GlassDialogClose variant="solid" className="primary-action" value="confirm">
            {confirmation?.action}
          </GlassDialogClose>
        </GlassDialogFooter>
      </GlassDialogContent>
    </GlassDialog>
    <GlassDialog open={!!notice} onOpenChange={open => { if (!open) send("dismissNotice") }}>
      <GlassDialogContent className="workspace-dialog">
        <GlassDialogTitle>提示</GlassDialogTitle>
        <GlassDialogDescription className="whitespace-pre-line">{notice}</GlassDialogDescription>
        <GlassDialogFooter><GlassDialogClose onClick={() => send("dismissNotice")}>好</GlassDialogClose></GlassDialogFooter>
      </GlassDialogContent>
    </GlassDialog>
    <GlassDialog open={!!state.compactDetail} onOpenChange={open => { if (!open) send("closeDetails") }}>
      <GlassDialogContent className="workspace-dialog compact-details">
        <GlassDialogTitle>壁纸详情</GlassDialogTitle>
        <DetailsWorkspace item={item} state={state.inspectorState} send={send}/>
        <GlassDialogFooter><GlassDialogClose onClick={() => send("closeDetails")}>关闭</GlassDialogClose></GlassDialogFooter>
      </GlassDialogContent>
    </GlassDialog>
  </>
}

function ExportBar({ state }) {
  const pending = useRef(null)
  const [status, setStatus] = useState("")
  const [reset, setReset] = useState(0)
  const enabled = state.canExport ?? state.selected.length > 0
  const jobIsActive = job => ["queued", "inspecting", "running", "cancelling"].includes(job.state)

  useEffect(() => {
    const request = pending.current
    if (!request) return
    const receipt = state.exportReceipt
    if (receipt?.requestID === request.id && receipt.outcome !== "submitted") {
      pending.current = null
      if (receipt.outcome === "cancelled") {
        setStatus("")
        setReset(value => value + 1)
      }
      request.reject(new Error(receipt.outcome))
      return
    }
    const tasks = receipt?.requestID === request.id
      ? state.jobs.filter(job => receipt.jobIDs.includes(job.id))
      : state.jobs.filter(job => !request.original.has(job.id))
    if (!tasks.length) return
    const active = tasks.find(jobIsActive)
    if (active) {
      setStatus(active.label)
      return
    }
    pending.current = null
    const succeeded = tasks.every(job => job.state === "completed" || job.state === "success" || job.state === "succeeded")
    setStatus(succeeded ? "已完成" : tasks.length > 1 ? "查看队列结果" : tasks[0].label)
    if (succeeded) request.resolve()
    else request.reject(new Error("export finished with issues"))
  }, [state])

  function start() {
    return new Promise((resolve, reject) => {
      if (pending.current) return reject(new Error("export is active"))
      const id = globalThis.crypto?.randomUUID?.() ?? String(performance.now())
      pending.current = { id, resolve, reject, original: new Set(state.jobs.map(job => job.id)) }
      setStatus("准备导出")
      send("export", { requestID: id })
    })
  }

  const selectedLabel = state.selected.length ? `已选 ${state.selected.length} 张壁纸` : "选择壁纸后即可导出"
  return <footer className="export-bar">
    <div className="export-selection">
      <Icon name="picture"/>
      <div><strong>{state.selected.length === 1 && state.focused?.title ? state.focused.title : selectedLabel}</strong>
        {state.selected.length === 1 && state.focused?.title && <small>{selectedLabel}</small>}</div>
    </div>
    {state.focused?.canExtract && <GlassButton size="sm" className="compact-pill preview-trigger" aria-label="预览包内容" title="预览包内容（⌥⌘P）"
      icon={<Icon name="preview"/>} onClick={() => send("previewPackage")}>预览</GlassButton>}
    <GlassButton size="sm" className="square-control" aria-label="图片导出规则" title="场景质量与图片导出规则"
      aria-pressed={state.filteredExport} icon={<Icon name="settings"/>} onClick={() => send("exportRules")}/>
    <GlassActionButton className="primary-action" material="tinted" size="xs" separateArrow={false}
      onAction={start} resetKey={reset} resetAfter={2600}
      pendingLabel={state.pendingConfirmation ? "等待确认" : status || "准备导出"}
      successLabel="已完成" errorLabel={status || "查看队列结果"}
      disabled={!enabled}>
      {state.exportTitle || "导出"}
    </GlassActionButton>
  </footer>
}

function App() {
  const [state, setState] = useState(empty)
  const [ready, setReady] = useState(false)
  const [context, setContext] = useState(null)

  useEffect(() => {
    window.pkdReceive = packet => {
      const next = packet.state ?? packet
      if (next.thumbnailRevision != null && thumbnailRevision !== next.thumbnailRevision) {
        thumbnailRevision = next.thumbnailRevision
        thumbnailCache.clear()
        pendingThumbnails.clear()
        for (const listeners of thumbnailListeners.values()) listeners.forEach(notify => notify())
      }
      document.documentElement.dataset.theme = next.dark ? "dark" : "light"
      document.documentElement.dataset.reducedMotion = String(!!next.reducedMotion)
      document.documentElement.dataset.accent = next.accent || "system"
      document.documentElement.dataset.fontScale = next.fontScale || "standard"
      setState(previous => ({
        ...empty,
        ...next,
        items: packet.items ? reconcileItems(previous.items, packet.items) : previous.items,
        selected: next.selected?.length === previous.selected.length
          && next.selected.every((id, index) => id === previous.selected[index]) ? previous.selected : (next.selected ?? empty.selected),
      }))
      setReady(true)
    }
    window.pkdThumbnails = receiveThumbnails
    window.pkdSelectAll = () => {
      const active = document.activeElement
      if (active instanceof HTMLInputElement || active instanceof HTMLTextAreaElement) active.select()
      else send("selectAll")
    }
    send("ready")
    return () => {
      delete window.pkdReceive
      delete window.pkdThumbnails
      delete window.pkdSelectAll
    }
  }, [])

  const focusedID = state.route === "library" && (state.inspector || state.compactDetail) ? state.focused?.id : null
  const focusedThumbnail = useThumbnail(focusedID, true, state.thumbnailRevision)
  const searchLayers = useMemo(() => [{
    value: "wallpapers",
    label: "壁纸",
    icon: <Icon name="picture"/>,
    items: state.items.map(item => ({ value: item.id, label: item.title, keywords: [item.kind] })),
  }], [state.items])

  if (surface !== "workspace") {
    if (!ready || !state.value) return <div className="surface-loading" role="status">正在打开…</div>
    if (surface === "gallery") return <ResultsWorkspace state={state.value} send={send}/>
    return <PreferencesWorkspace state={state.value} surface={surface} send={send}/>
  }

  const isLibrary = state.route === "library"
  const hasInspector = isLibrary && state.inspector && !state.compactDetail
  const detailsOpen = state.inspector || state.compactDetail
  const detailsLabel = detailsOpen ? "隐藏详情侧栏" : "显示详情侧栏"
  const focused = state.focused ? { ...state.focused, thumbnail: focusedThumbnail } : null
  const count = state.items.length
  const selectedFilter = state.filters.find(filter => filter.id === state.filter)
  const heading = state.filter === "all" ? (state.sourceSummary || "素材库") : selectedFilter?.label || "素材库"

  return <div className={`app-layout ${state.sidebar === false ? "no-sidebar" : ""} ${hasInspector ? "shows-inspector" : ""}`}>
    {state.sidebar === false ? <NavigationMenu state={state}/> : <Sidebar state={state}/>}
    <main className="library" hidden={!isLibrary}>
      <header className="library-header">
        <div className="library-title"><h1 title={heading}>{heading}</h1><p aria-live="polite">{state.scanning ? "正在扫描…" : `${count} 项壁纸`}</p></div>
        <GlassSearch label="搜索壁纸" placeholder="搜索壁纸" height={32} buttonGlass className="library-search"
          layers={searchLayers}
          onQueryChange={value => send("search", { value })}
          onAction={item => send("select", { id: item.value })}/>
        <GlassButton size="sm" icon={<Icon name="folder"/>} iconPosition="start" className="!px-3"
          onClick={() => send("import")} disabled={state.busy}>打开壁纸包…</GlassButton>
      </header>
      <div className="library-toolbar">
        <GlassTabs aria-label="壁纸类型" value={state.xray ? "xray" : "all"} size="sm"
          options={[{ value: "all", label: "全部类型" }, { value: "xray", label: "仅 X-Ray" }]}
          onValueChange={value => send("xray", { value: value === "xray" })}/>
        {state.sorts.length > 0 && <GlassSelect className="sort-control" label="排序方式" value={state.sort}
          menuWidth={188} staticPointerLight
          options={state.sorts.map(({ id, label }) => ({ value: id, label }))}
          onValueChange={value => { if (value) send("sort", { value }) }}/>}
        <GlassButton size="sm" className={`!px-3${state.multiSelecting ? " primary-action" : ""}`}
          material={state.multiSelecting ? "tinted" : "clear"} aria-pressed={!!state.multiSelecting}
          title={state.multiSelecting ? "退出多选" : "开启多选"} onClick={() => send("toggleMultiSelect")}>
          多选
        </GlassButton>
        <div className="library-tools" role="group" aria-label="素材库操作">
          <GlassButton size="sm" className="square-control" icon={<Icon name="sources"/>}
            aria-label="管理素材库" title="管理素材库与重复检查" onClick={() => send("libraries")}/>
          <GlassMenu>
            <GlassMenuTrigger className="square-control !border-transparent" aria-label="更多操作">
              <Icon name="more"/>
            </GlassMenuTrigger>
            <GlassMenuContent align="end">
              <GlassMenuItem onSelect={() => send("libraries")}>管理素材库…</GlassMenuItem>
              <GlassMenuItem onSelect={() => send("exportRules")}>图片导出规则…</GlassMenuItem>
              <GlassMenuItem onSelect={() => send("density")}>{state.compactGrid ? "标准网格" : "紧凑网格"}</GlassMenuItem>
              {state.filter === "recent" && <GlassMenuItem onSelect={() => send("clearRecent")}>清除最近使用</GlassMenuItem>}
              <GlassMenuItem onSelect={() => send("openOutputRoot")}>打开保存文件夹</GlassMenuItem>
              <GlassMenuSeparator/>
              <GlassMenuSub>
                <GlassMenuSubTrigger disabled={!state.canExport}>选择本次导出方式</GlassMenuSubTrigger>
                <GlassMenuSubContent>
                  {modes.map(([id, label]) => <GlassMenuItem key={id} onSelect={() => send("export", { mode: id })}>{label}</GlassMenuItem>)}
                </GlassMenuSubContent>
              </GlassMenuSub>
            </GlassMenuContent>
          </GlassMenu>
          <GlassButton size="sm" className="square-control" icon={<Icon name="refresh"/>}
            aria-label="刷新素材库" title="刷新素材库" disabled={state.scanning} onClick={() => send("refresh")}/>
          <GlassButton size="sm" className="square-control" icon={<Icon name="sidebar"/>}
            aria-label={detailsLabel} title={detailsLabel} aria-pressed={detailsOpen} onClick={() => send("details")}/>
        </div>
      </div>
      <section className="library-scroll" aria-label="壁纸列表">
        {(state.filteringSource || state.offlineLibraries > 0) && <div className="selection-notice">
          {state.filteringSource && <><span>{state.sourceSummary}</span><GlassButton size="sm" className="compact-pill" onClick={() => send("showAllSources")}>全部位置</GlassButton></>}
          {state.offlineLibraries > 0 && <button className="source-warning" onClick={() => send("libraries")}>{state.offlineLibraries} 个位置未载入</button>}
        </div>}
        {state.hiddenSelection > 0 && <div className="selection-notice">
          <span>{state.hiddenSelection} 项已选壁纸不在当前列表</span>
          <GlassButton size="sm" className="compact-pill" onClick={() => send("clearHiddenSelection")}>清除隐藏选择</GlassButton>
        </div>}
        {state.items.length ? <WallpaperGrid key={state.thumbnailRevision} items={state.items} selected={state.selected} multiSelecting={state.multiSelecting}
          compact={state.compactGrid} showThumbnails={state.showThumbnails} onContext={setContext}/> : <p className="empty-library">{!ready ? "正在打开素材库…" : state.query ? "没有匹配的壁纸" : "这里还没有壁纸"}</p>}
      </section>
      <ExportBar state={state}/>
      {state.dropping && <div className="drop-cover">释放以导入壁纸包</div>}
    </main>
    {!isLibrary && state.operations && <OperationsWorkspace state={state.operations} send={send}/>}
    {hasInspector && <DetailsWorkspace item={focused} state={state.inspectorState} send={send}/>}
    {isLibrary && <CardMenu context={context} onClose={() => setContext(null)}/>}
    <WorkspaceDialogs state={state} item={focused}/>
  </div>
}

createRoot(document.getElementById("app")).render(<App/>)
