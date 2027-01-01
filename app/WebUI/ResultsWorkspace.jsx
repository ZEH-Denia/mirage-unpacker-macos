import { useEffect, useRef, useState } from "react"
import { GlassButton } from "./.reference/src/components/liquid-glass/glass-button"
import { GlassButtonGroup, GlassButtonGroupItem } from "./.reference/src/components/liquid-glass/glass-button-group"
import { GlassTabs } from "./.reference/src/components/liquid-glass/glass-tabs"
import { RangeSlider } from "./.reference/src/components/liquid-glass/controls/RangeSlider"

const paths = {
  close: "m6 6 12 12m0-12L6 18",
  left: "m15 6-6 6 6 6",
  right: "m9 6 6 6-6 6",
  folder: "M3 6h7l2 3h9v10H3V6Z",
  picture: "M3 4h18v16H3zM3 16l6-6 6 6 3-3 3 3M15 8h2",
  star: "m12 3 2.8 5.7 6.2.9-4.5 4.4 1.1 6.2-5.6-3-5.6 3 1.1-6.2L3 9.6l6.2-.9L12 3Z",
}

function Icon({ name }) {
  return <svg aria-hidden="true" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round"><path d={paths[name]}/></svg>
}

function ResultImage({ preview, name, zoom, decoding }) {
  const viewport = useRef(null)
  const [size, setSize] = useState({ width: 0, height: 0 })

  useEffect(() => {
    const element = viewport.current
    if (!element) return
    const observer = new ResizeObserver(([entry]) => {
      const { width, height } = entry.contentRect
      setSize({ width, height })
    })
    observer.observe(element)
    return () => observer.disconnect()
  }, [])

  useEffect(() => {
    const element = viewport.current
    if (element) {
      element.scrollLeft = 0
      element.scrollTop = 0
    }
  }, [preview?.source])

  const scale = preview ? Math.min(size.width / preview.width, size.height / preview.height) * zoom / 100 : 0
  return <div className="result-viewport" ref={viewport}>
    {preview ? (
      <div className="result-image-plane" style={{
        width: Math.max(size.width, preview.width * scale),
        height: Math.max(size.height, preview.height * scale),
      }}>
        <img src={preview.source} alt={name} draggable="false" style={{
          width: preview.width * scale, height: preview.height * scale,
        }}/>
      </div>
    ) : (
      <div className="result-preview-message" role="status">
        <Icon name="picture"/>
        {decoding ? "正在读取图片…" : "无法预览此文件"}
      </div>
    )}
  </div>
}

export function ResultsWorkspace({ state, send }) {
  const workspace = useRef(null)
  const list = useRef(null)
  const [zoom, setZoom] = useState(100)
  const items = state?.items ?? []
  const index = state?.selectedIndex
  const selected = items[index]
  const multiple = items.length > 1
  const canStep = multiple && !!selected
  const loading = state?.loading ?? true

  useEffect(() => { workspace.current?.focus({ preventScroll: true }) }, [])
  useEffect(() => {
    setZoom(100)
    const active = list.current?.querySelector('button[aria-current="true"]')
    if (!active) return
    if (list.current.contains(document.activeElement)) active.focus({ preventScroll: true })
    active.scrollIntoView({ block: "nearest" })
  }, [index])

  useEffect(() => {
    const navigate = event => {
      if (event.defaultPrevented || event.isComposing || event.metaKey || event.ctrlKey || event.altKey) return
      if (event.key === "Escape") {
        event.preventDefault()
        send("galleryClose")
        return
      }
      if (!canStep) return
      if (event.target instanceof Element &&
          event.target.closest("input, textarea, [role=slider], [contenteditable=true]")) return
      const inList = event.target instanceof Node && list.current?.contains(event.target)
      const previous = event.key === "ArrowLeft" || (inList && event.key === "ArrowUp")
      const next = event.key === "ArrowRight" || (inList && event.key === "ArrowDown")
      if (!previous && !next) return
      event.preventDefault()
      send(previous ? "galleryPrevious" : "galleryNext")
    }
    window.addEventListener("keydown", navigate)
    return () => window.removeEventListener("keydown", navigate)
  }, [canStep, send])

  return <main className="results-workspace" tabIndex={-1} ref={workspace} aria-label="导出图片预览">
    <header className="results-header">
      <GlassButton size="sm" className="square-control" icon={<Icon name="close"/>}
        aria-label="关闭结果预览" onClick={() => send("galleryClose")}/>
      <div className="results-heading">
        <h1>{state?.title ?? "导出结果"}</h1>
        {multiple && <p>第 {index == null ? 1 : index + 1} 张，共 {items.length} 张</p>}
      </div>
      <GlassButton size="sm" icon={<Icon name="folder"/>} onClick={() => send("galleryReveal")}>在 Finder 中显示</GlassButton>
    </header>

    {loading || !items.length ? (
      <section className="results-empty" role="status">
        <Icon name="picture"/>
        <h2>{loading ? "正在读取导出图片…" : "没有可预览的图片"}</h2>
        {!loading && <p>{state?.error ?? "文件可能已移动、删除或未成功导出。"}</p>}
      </section>
    ) : (
      <div className={multiple ? "results-layout" : "results-layout single-image"}>
        {multiple && <nav className="results-list" aria-label="导出图片" ref={list}>
          <ul>
            {items.map((item, i) => <li key={i}>
              <button aria-current={i === index ? "true" : undefined} tabIndex={i === index ? 0 : -1}
                onClick={() => send("gallerySelect", { index: i })}>
                <strong title={item.name}>{item.name}</strong><span>{item.role}</span>
              </button>
            </li>)}
          </ul>
        </nav>}
        <section className="results-preview">
          <ResultImage preview={state.preview} name={selected?.name} zoom={zoom} decoding={state.decoding}/>
          <div className="results-preview-information">
            {selected && <p>{selected.detail}</p>}
            {selected?.isScenePreview && <p>整图为静态画面，部分动态效果已省略。</p>}
          </div>
          <footer className="results-toolbar">
            {multiple && <GlassButtonGroup size="sm" material="clear" aria-label="图片导航">
              <GlassButtonGroupItem aria-label="上一张" disabled={!index}
                onClick={() => send("galleryPrevious")}><Icon name="left"/></GlassButtonGroupItem>
              <GlassButtonGroupItem aria-label="下一张" disabled={index === items.length - 1}
                onClick={() => send("galleryNext")}><Icon name="right"/></GlassButtonGroupItem>
            </GlassButtonGroup>}
            <div className="results-zoom" style={{ "--zoom-position": `${(zoom - 50) / 2.5}%` }}>
              <RangeSlider label="预览缩放" size="sm" min={50} max={300} value={zoom}
                color={getComputedStyle(document.documentElement).getPropertyValue("--action-blue").trim()}
                showValue={false} onChange={setZoom}/>
              <output aria-label="相对适应窗口的缩放倍数" title="相对适应窗口的缩放倍数">{zoom === 100 ? "适应" : `×${Number((zoom / 100).toFixed(2))}`}</output>
            </div>
            <GlassButton size="sm" onClick={() => setZoom(100)}>适应窗口</GlassButton>
            <GlassButton size="sm" disabled={!selected} title="直接读取原文件，按屏幕像素查看"
              onClick={() => send("galleryPixels", { index })}>原图 1:1</GlassButton>
          </footer>
        </section>
      </div>
    )}
  </main>
}

function InspectorLogs({ logs, send }) {
  const viewport = useRef(null)
  const follow = useRef(true)
  useEffect(() => {
    const element = viewport.current
    if (element && follow.current) element.scrollTop = element.scrollHeight
  }, [logs])

  return <>
    <div className="reference-log-actions">
      <GlassButton size="sm" className="compact-pill" disabled={!logs} onClick={() => send("inspectorCopyLogs")}>复制</GlassButton>
      <GlassButton size="sm" className="compact-pill" disabled={!logs} onClick={() => send("inspectorClearLogs")}>清空</GlassButton>
      <GlassButton size="sm" className="compact-pill" onClick={() => send("inspectorOpenLogs")}>打开日志</GlassButton>
    </div>
    {logs ? <pre className="reference-log" tabIndex={0} aria-label="引擎日志" ref={viewport} onScroll={event => {
      const { scrollTop, scrollHeight, clientHeight } = event.currentTarget
      follow.current = scrollHeight - scrollTop - clientHeight < 32
    }}>{logs}</pre> : <p className="empty-inspector">暂无日志。解包时会实时显示引擎输出。</p>}
  </>
}

export function DetailsWorkspace({ item, state, send }) {
  const logTab = state?.canShowLogs && state.tab === "logs"
  const itemID = item?.id
  useEffect(() => {
    if (itemID && !logTab) send("inspectorLoadItem", { id: itemID })
  }, [itemID, logTab, send])

  return <aside className="inspector reference-details" aria-label="检查器">
    {state?.canShowLogs && <GlassTabs
      aria-label="检查器页面"
      size="sm"
      value={state.tab}
      options={[{ value: "detail", label: "详情" }, { value: "logs", label: "日志" }]}
      onValueChange={tab => send("inspectorTab", { tab })}
    />}
    {logTab ? <InspectorLogs logs={state.logs} send={send}/> : <>
      <h2>壁纸详情</h2>
      {item ? <>
        <div className="inspector-image">
          {item.thumbnail ? <img className="wallpaper-image" src={item.thumbnail} alt="" draggable="false"/>
            : <span className="image-placeholder"><Icon name="picture"/></span>}
        </div>
        <h3>{item.title}</h3>
        <dl>
          <div><dt>素材类型</dt><dd>{item.kind}</dd></div>
          {item.sizeText && <div><dt>文件大小</dt><dd>{item.sizeText}</dd></div>}
          <div><dt>导出记录</dt><dd>{item.resultLabel ?? "无"}</dd></div>
          {item.xray && <div><dt>X-Ray</dt><dd>包含</dd></div>}
        </dl>
        <div className="inspector-actions">
          <button className="favorite-button" aria-pressed={item.favorite} onClick={() => send("favorite")}>
            <Icon name="star"/>{item.favorite ? "取消收藏" : "收藏"}
          </button>
          {item.hasResult && <>
            <GlassButton size="sm" className="compact-pill" onClick={() => send("results")}>查看结果</GlassButton>
            <GlassButton size="sm" className="compact-pill" onClick={() => send("inspectorRevealOutput")}>打开保存文件夹</GlassButton>
          </>}
        </div>
        {state?.exportNote && <p className="reference-inspector-note">{state.exportNote}</p>}
      </> : <p className="empty-inspector">选择一张壁纸查看详情</p>}
    </>}
  </aside>
}
