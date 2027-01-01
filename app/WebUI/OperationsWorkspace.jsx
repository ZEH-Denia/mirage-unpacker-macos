import { useEffect, useState } from "react"
import { GlassButton } from "./.reference/src/components/liquid-glass/glass-button"
import { GlassDropdownMenu, GlassDropdownMenuContent, GlassDropdownMenuItem, GlassDropdownMenuTrigger } from "./.reference/src/components/liquid-glass/glass-dropdown-menu"
import { GlassDialog, GlassDialogClose, GlassDialogContent, GlassDialogDescription, GlassDialogFooter, GlassDialogTitle } from "./.reference/src/components/liquid-glass/glass-dialog"

const queueFilters = [
  { value: "all", label: "全部" },
  { value: "active", label: "未结束" },
  { value: "attention", label: "需处理" },
  { value: "finished", label: "已结束" },
]

function operationButton(label, onClick, disabled = false) {
  return <GlassButton size="sm" className="compact-pill" onClick={onClick} disabled={disabled}>{label}</GlassButton>
}

function OperationsHeader({ title, summary, children }) {
  return <header className="operation-header">
    <div className="library-title"><h1>{title}</h1><p>{summary}</p></div>
    {children && <div className="operation-actions">{children}</div>}
  </header>
}

function EmptyOperations({ title, detail }) {
  return <div className="operation-empty"><strong>{title}</strong><p>{detail}</p></div>
}

function JobEntry({ job, send }) {
  const action = (name) => () => send(name, { id: job.id })

  return <li className="operation-job">
    <div className="operation-title-row">
      <div className="operation-file-title">
        <strong title={job.title}>{job.title}</strong>
        <span>{job.size}</span>
      </div>
      <span className="operation-status" data-state={job.state}>{job.status}</span>
    </div>
    {job.isRunning && <progress className="operation-progress" max="1" value={job.fraction} aria-label={job.phase || "任务进度"}/>}
    {job.result && <p className="operation-detail">{job.result}</p>}
    {job.note && <p className="operation-detail">{job.note}</p>}
    {job.details.length > 0 && <details className="operation-technical">
      <summary>查看详情</summary>
      {job.details.map((line, index) => <p className="operation-detail" key={index}>{line}</p>)}
    </details>}
    <div className="operation-job-footer">
      <div className="operation-actions">
        {job.canCancel && operationButton("取消", action("operationQueueCancel"), job.state === "cancelling")}
        {job.canRetry && operationButton("重试", action("operationQueueRetry"))}
        {job.hasResults && operationButton("查看图片", action("operationQueuePictures"))}
        {job.hasResults && operationButton("在 Finder 中显示", action("operationQueueReveal"))}
        {job.exportTitle && operationButton(job.exportTitle, action("operationQueueExport"))}
      </div>
      {job.duration && <span className="operation-detail">{job.duration}</span>}
    </div>
  </li>
}

function QueueWorkspace({ queue, send }) {
  const [filter, setFilter] = useState("all")
  useEffect(() => { if (!queue.jobs.length) setFilter("all") }, [queue.jobs.length])
  const jobs = queue.jobs.filter(job => {
    if (filter === "active") return !job.isTerminal
    if (filter === "attention") return job.state === "failed" || job.state === "partial"
    if (filter === "finished") return job.isTerminal
    return true
  })

  return <section className="operation-workspace">
    <OperationsHeader title="队列" summary={queue.summary}>
      {(queue.isPaused || queue.canPause) && operationButton(queue.isPaused ? "继续" : "暂停队列", () => send("operationQueuePause"))}
      {queue.canRetryFailed && operationButton("重试失败项", () => send("operationQueueRetryFailed"))}
      {queue.canRemoveFinished && operationButton("清除已结束", () => send("operationQueueClearFinished"))}
    </OperationsHeader>
    {queue.isPaused && <p className="operation-detail" role="status">队列已暂停。点击「继续」启动等候中的任务。</p>}
    {queue.recoveryError && <p className="operation-detail" role="alert">{queue.recoveryError}</p>}
    {queue.recoveryCount > 0 && <div className="operation-toolbar recovery-actions">
      <span>有 {queue.recoveryCount} 个中断任务，可从未完成的任务开始。</span>
      {operationButton("恢复", () => send("operationQueueRestore"))}
      {operationButton("放弃恢复", () => send("operationQueueDiscard"))}
    </div>}
    {queue.jobs.length > 0 && <div className="operation-toolbar queue-filters" role="group" aria-label="任务范围">
      {queueFilters.map(({ value, label }) => <button type="button" key={value}
        aria-pressed={filter === value} onClick={() => setFilter(value)}>{label}</button>)}
    </div>}
    {queue.jobs.length === 0 && queue.recoveryCount > 0 ? null : !queue.jobs.length ? <EmptyOperations title="队列为空" detail="在素材库中选中壁纸，然后按 ⌘↩ 或点击导出按钮。"/>
      : !jobs.length ? <EmptyOperations title="没有符合条件的任务" detail="切换任务范围可以查看其他任务。"/>
      : <div className="operation-list-scroll"><ul className="operation-list">
        {jobs.map(job => <JobEntry key={job.id} job={job} send={send}/>)}
      </ul></div>}
  </section>
}

function StorageEntry({ item, send }) {
  const [menuOpen, setMenuOpen] = useState(false)
  const metadata = <span className="operation-storage-info">
    <span className="operation-storage-title">
      <strong title={item.name}>{item.name}</strong>
      <span className="operation-ownership" data-owner={item.ownership}>{item.ownershipLabel}</span>
    </span>
    <span className="operation-detail">{item.details}</span>
    {item.note && <span className="operation-detail">{item.note}</span>}
  </span>

  return <li className="operation-storage-row" data-selected={item.selected ? "" : undefined}
    onContextMenu={event => { event.preventDefault(); setMenuOpen(true) }}>
    <div className="operation-storage-main">
      {item.canClean
        ? <label className="operation-storage-label">
          <input type="checkbox" checked={item.selected} aria-label={`选择 ${item.name}`}
            onChange={event => send("operationStorageSelect", { id: item.id, selected: event.target.checked })}/>
          {metadata}
        </label>
        : <div className="operation-storage-label"><span className="operation-selection-spacer"/>{metadata}</div>}
      {item.canReviewLegacy && <button type="button" className="operation-inline-action"
        onClick={() => send("operationStorageReviewLegacy", { id: item.id })}>检查旧产物…</button>}
    </div>
    <span className="operation-size">{item.size}</span>
    <GlassDropdownMenu open={menuOpen} onOpenChange={setMenuOpen}>
      <GlassDropdownMenuTrigger aria-label={`${item.name}的操作`} className="compact-square-control !border-transparent">···</GlassDropdownMenuTrigger>
      <GlassDropdownMenuContent align="end" data-glass-static-pointer="">
        <GlassDropdownMenuItem onSelect={() => send("operationStorageReveal", { id: item.id })}>在 Finder 中显示</GlassDropdownMenuItem>
        {item.canClean && <GlassDropdownMenuItem destructive
          onSelect={() => send("operationStorageReviewItem", { id: item.id })}>移到废纸篓…</GlassDropdownMenuItem>}
        {item.canReviewLegacy && <GlassDropdownMenuItem
          onSelect={() => send("operationStorageReviewLegacy", { id: item.id })}>检查旧产物…</GlassDropdownMenuItem>}
      </GlassDropdownMenuContent>
    </GlassDropdownMenu>
  </li>
}

function CleanupPlanDialog({ plan, send }) {
  useEffect(() => {
    if (!plan) return
    const id = plan.id
    return () => { send("operationStorageCancelPlan", { plan: id }) }
  }, [plan?.id, send])

  if (!plan) return null
  const token = { plan: plan.id }

  return <GlassDialog alert open onOpenChange={(open, details) => {
    if (!open) send(details?.returnValue === "confirm" ? "operationStorageConfirmPlan" : "operationStorageCancelPlan", token)
  }}>
    <GlassDialogContent className="operation-plan-dialog" initialFocus="[data-cancel-cleanup]">
      <GlassDialogTitle>{plan.isLegacyReview ? "确认清理旧产物" : "确认清理"}</GlassDialogTitle>
      <GlassDialogDescription>{plan.headline}</GlassDialogDescription>
      <p className="operation-detail">{plan.safetyNote}</p>
      <div className="operation-plan-scroll" aria-label="待清理目录">
        <ul className="operation-plan-list">
          {plan.accepted.map(row => <li key={row.id}>
            <div><strong>{row.path}</strong><p className="operation-detail">{row.details}</p></div>
            {operationButton("在 Finder 中显示", () => send("operationStorageRevealPlanItem", { ...token, id: row.id }))}
          </li>)}
        </ul>
        {plan.rejected.length > 0 && <section className="operation-rejected">
          <h3>已跳过 {plan.rejected.length} 项</h3>
          <ul className="operation-plan-list">
            {plan.rejected.map(row => <li key={row.id}>
              <div><strong>{row.path}</strong><p className="operation-detail">{row.details}</p></div>
            </li>)}
          </ul>
        </section>}
      </div>
      <GlassDialogFooter>
        <GlassDialogClose data-cancel-cleanup="">取消</GlassDialogClose>
        <GlassDialogClose variant="solid" className="primary-action" value="confirm"
          disabled={!plan.accepted.length}>移到废纸篓</GlassDialogClose>
      </GlassDialogFooter>
    </GlassDialogContent>
  </GlassDialog>
}

function StorageWorkspace({ storage, send }) {
  useEffect(() => {
    if (!storage.sections.length && !storage.isScanning) send("operationStorageRefresh")
  }, [send])

  return <section className="operation-workspace">
    <OperationsHeader title="存储" summary={storage.summary}>
      {operationButton("刷新", () => send("operationStorageRefresh"), storage.isScanning)}
      {operationButton(storage.allSelected ? "取消全选" : "全选", () => send("operationStorageToggleAll"), !storage.canSelect)}
      {operationButton("移到废纸篓…", () => send("operationStorageReviewSelection"), !storage.canCleanSelection)}
    </OperationsHeader>
    {storage.warnings.length > 0 && <aside className="operation-warnings" aria-label="清理限制">
      <strong>部分文件夹无法安全清理</strong>
      <ul>{storage.warnings.map((warning, index) => <li key={`${index}:${warning}`}>{warning}</li>)}</ul>
      <p>旧记录需要逐项确认，无法确认归属的文件夹只供查看。</p>
    </aside>}
    {!storage.sections.length ? <EmptyOperations
      title={storage.isScanning ? "正在统计…" : "没有可清理的内容"}
      detail={storage.isScanning ? "正在计算各目录占用。" : "解包产物与导出图片会出现在这里。"}
      /> : <div className="operation-list-scroll">
        {storage.sections.map(group => <section className="operation-storage-section" key={group.id}>
          <header><h2>{group.title}</h2><span>{group.size}</span></header>
          <ul className="operation-list">{group.items.map(item => <StorageEntry key={item.id} item={item} send={send}/>)}</ul>
        </section>)}
      </div>}
    <CleanupPlanDialog plan={storage.plan} send={send}/>
    {storage.result && <GlassDialog alert open onOpenChange={open => { if (!open) send("operationStorageDismissResult") }}>
      <GlassDialogContent>
        <GlassDialogTitle>清理结果</GlassDialogTitle>
        <GlassDialogDescription className="operation-result-message">{storage.result}</GlassDialogDescription>
        <GlassDialogFooter><GlassDialogClose variant="solid" className="primary-action">好</GlassDialogClose></GlassDialogFooter>
      </GlassDialogContent>
    </GlassDialog>}
  </section>
}

export default function OperationsWorkspace({ state, send }) {
  if (state?.route === "queue" && state.queue) return <QueueWorkspace queue={state.queue} send={send}/>
  if (state?.route === "storage" && state.storage) return <StorageWorkspace storage={state.storage} send={send}/>
  return null
}
