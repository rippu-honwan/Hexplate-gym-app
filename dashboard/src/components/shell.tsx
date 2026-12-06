import { useEffect, useState } from 'react'
import { Check, ChevronDown, Hexagon, Languages, Menu, Moon, Sun } from 'lucide-react'
import { DropdownMenu as DropdownPrimitive, Menubar as MenubarPrimitive } from 'radix-ui'
import { Button } from '@/components/ui/button'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { Sheet, SheetContent, SheetDescription, SheetTitle } from '@/components/ui/sheet'
import { ToggleGroup, ToggleGroupItem } from '@/components/ui/toggle-group'
import { useI18n, type LangCode } from '@/i18n'
import { RANGES, SPLITS, type RangeKey, type SplitFilter } from '@/lib/analytics'
import { cn } from '@/lib/utils'
import { NAV_GROUPS, TOP_NAV_ITEMS, VIEW_MAP, type NavGroupKey, type ViewKey } from '@/nav'

export type { ViewKey } from '@/nav'

const FOCUS = 'outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-1 focus-visible:ring-offset-background'
const MENU_PANEL =
  'z-50 min-w-48 overflow-hidden rounded-lg border border-border bg-popover p-1 text-popover-foreground shadow-md data-[state=open]:animate-in data-[state=open]:fade-in-0 data-[state=closed]:animate-out data-[state=closed]:fade-out-0'
const MENU_ITEM = 'relative flex cursor-default select-none items-start gap-2 rounded-md px-2.5 py-2 text-[13px] outline-none data-[highlighted]:bg-accent data-[highlighted]:text-accent-foreground'

function Brand({ onClick }: { onClick?: () => void }) {
  return (
    <button type="button" onClick={onClick} className={cn('flex shrink-0 items-center gap-2 rounded-md px-1 py-1', FOCUS)}>
      <span className="grid size-6 place-items-center rounded-[5px] bg-primary text-primary-foreground">
        <Hexagon className="size-3.5" style={{ strokeWidth: 2.25 }} aria-hidden />
      </span>
      <span className="text-[15px] font-semibold tracking-tight">Hexplate</span>
    </button>
  )
}

// Underlined, not filled: the active place is a hairline in the primary colour.
const barLink = (active: boolean) =>
  cn(
    'relative inline-flex h-14 items-center gap-1 px-2.5 text-[13px] whitespace-nowrap text-muted-foreground transition-colors duration-150 hover:text-foreground aria-expanded:text-foreground',
    FOCUS,
    'focus-visible:ring-inset focus-visible:ring-offset-0',
    active && 'font-medium text-foreground after:absolute after:inset-x-2.5 after:bottom-0 after:h-0.5 after:bg-primary after:content-[""]',
  )

function GroupMenus({ view, onSelect }: { view: ViewKey; onSelect: (v: ViewKey) => void }) {
  const { t } = useI18n()
  const activeGroup = VIEW_MAP[view]?.group
  return (
    <MenubarPrimitive.Root className="flex items-center">
      {NAV_GROUPS.map((group) => (
        <MenubarPrimitive.Menu key={group.key} value={group.key}>
          <MenubarPrimitive.Trigger className={barLink(activeGroup === group.key)} title={t(group.label)}>
            <group.icon className="size-4 lg:hidden" aria-hidden />
            <span className="sr-only lg:not-sr-only">{t(group.label)}</span>
            <ChevronDown className="hidden size-3 opacity-60 lg:block" aria-hidden />
          </MenubarPrimitive.Trigger>
          <MenubarPrimitive.Portal>
            <MenubarPrimitive.Content align="start" sideOffset={0} className={cn(MENU_PANEL, 'w-72')}>
              {group.items.map((item) => {
                const Icon = item.icon
                const active = item.key === view
                return (
                  <MenubarPrimitive.Item key={item.key} onSelect={() => onSelect(item.key)} className={MENU_ITEM} aria-current={active ? 'page' : undefined}>
                    <Icon className={cn('mt-0.5 size-4 shrink-0', active ? 'text-primary' : 'text-muted-foreground')} aria-hidden />
                    <span className="min-w-0">
                      <span className={cn('block truncate', active && 'font-medium')}>{t(item.label)}</span>
                      <span className="mt-0.5 line-clamp-2 block text-[12px] leading-snug text-muted-foreground">{t(item.lede)}</span>
                    </span>
                  </MenubarPrimitive.Item>
                )
              })}
            </MenubarPrimitive.Content>
          </MenubarPrimitive.Portal>
        </MenubarPrimitive.Menu>
      ))}
    </MenubarPrimitive.Root>
  )
}

function LanguageMenu({ onSelect, busy }: { onSelect: (code: LangCode) => void; busy: boolean }) {
  const { lang, languages, t } = useI18n()
  return (
    <DropdownPrimitive.Root>
      <DropdownPrimitive.Trigger
        aria-label={t('Interface Language')}
        disabled={busy}
        className={cn('inline-flex h-8 items-center gap-1.5 rounded-md px-2 text-[12px] font-medium tracking-wide text-muted-foreground transition-colors duration-150 hover:text-foreground aria-expanded:text-foreground disabled:opacity-50', FOCUS)}
      >
        <Languages className="size-4" aria-hidden />
        {lang.toUpperCase()}
      </DropdownPrimitive.Trigger>
      <DropdownPrimitive.Portal>
        <DropdownPrimitive.Content align="end" sideOffset={6} className={cn(MENU_PANEL, 'min-w-40')}>
          {languages.map((opt) => (
            <DropdownPrimitive.Item key={opt.code} onSelect={() => onSelect(opt.code)} className={cn(MENU_ITEM, 'items-center')} lang={opt.code === 'zh' ? 'zh-Hant' : opt.code}>
              <span className="flex-1">{opt.label}</span>
              {opt.code === lang && <Check className="size-4 text-primary" aria-hidden />}
            </DropdownPrimitive.Item>
          ))}
        </DropdownPrimitive.Content>
      </DropdownPrimitive.Portal>
    </DropdownPrimitive.Root>
  )
}

function SourceBadge({ sample, onClick }: { sample: boolean; onClick: () => void }) {
  const { t } = useI18n()
  const label = sample ? t('Sample data') : t('Local')
  return (
    <button type="button" onClick={onClick} title={label} className={cn('inline-flex h-7 items-center gap-1.5 rounded-md border border-border px-2 text-[12px] text-muted-foreground transition-colors duration-150 hover:text-foreground', FOCUS)}>
      {/* hollow dot = sample data, solid dot = live server data */}
      <span className={cn('size-1.5 rounded-full', sample ? 'border border-muted-foreground' : 'bg-primary')} aria-hidden />
      <span className="hidden xl:inline">{label}</span>
      <span className="sr-only xl:hidden">{label}</span>
    </button>
  )
}

function MobileNavTree({ view, onSelect, aiConfigured }: { view: ViewKey; onSelect: (v: ViewKey) => void; aiConfigured?: boolean }) {
  const { t } = useI18n()
  const activeGroup = VIEW_MAP[view]?.group
  const [open, setOpen] = useState<Partial<Record<NavGroupKey, boolean>>>(activeGroup ? { [activeGroup]: true } : {})
  useEffect(() => {
    if (activeGroup) setOpen((p) => (p[activeGroup] ? p : { ...p, [activeGroup]: true }))
  }, [activeGroup])
  const row = (active: boolean) =>
    cn('flex min-h-10 w-full items-center gap-2.5 px-5 text-left text-[14px] transition-colors duration-150 hover:bg-accent', FOCUS, 'focus-visible:ring-inset focus-visible:ring-offset-0', active ? 'font-medium text-foreground shadow-[inset_2px_0_0_var(--primary)]' : 'text-muted-foreground')
  return (
    <nav aria-label={t('Dashboard views')} className="flex-1 overflow-y-auto pb-6">
      {TOP_NAV_ITEMS.map(({ key, label, icon: Icon }) => (
        <button key={key} type="button" onClick={() => onSelect(key)} aria-current={key === view ? 'page' : undefined} className={row(key === view)}>
          <Icon className="size-4 shrink-0" aria-hidden />
          <span className="truncate">{t(label)}</span>
          {key === 'ai-coach' && aiConfigured && <span className="ml-auto size-1.5 rounded-full bg-primary" aria-hidden />}
        </button>
      ))}
      {NAV_GROUPS.map((group) => {
        const expanded = Boolean(open[group.key])
        return (
          <div key={group.key} className="mt-2 border-t border-border pt-2">
            <button
              type="button"
              aria-expanded={expanded}
              onClick={() => setOpen((p) => ({ ...p, [group.key]: !p[group.key] }))}
              className={cn('flex min-h-9 w-full items-center px-5 text-left text-[12px] font-medium text-muted-foreground', FOCUS, 'focus-visible:ring-inset focus-visible:ring-offset-0')}
            >
              <span className="truncate">{t(group.label)}</span>
              <ChevronDown className={cn('ml-auto size-3.5 transition-transform duration-150', expanded && 'rotate-180')} aria-hidden />
            </button>
            {expanded &&
              group.items.map(({ key, label, icon: Icon }) => (
                <button key={key} type="button" onClick={() => onSelect(key)} aria-current={key === view ? 'page' : undefined} className={row(key === view)}>
                  <Icon className="size-4 shrink-0" aria-hidden />
                  <span className="truncate">{t(label)}</span>
                </button>
              ))}
          </div>
        )
      })}
    </nav>
  )
}

export function CommandBar(props: {
  view: ViewKey
  onSelect: (v: ViewKey) => void
  aiConfigured?: boolean
  dark: boolean
  onSetDark: (next: boolean) => void
  onSelectLang: (code: LangCode) => void
  langBusy: boolean
  source: 'mock' | 'local'
  serverReachable: boolean
}) {
  const { t } = useI18n()
  const [drawer, setDrawer] = useState(false)
  const isSample = props.source === 'mock'
  const select = (v: ViewKey) => {
    setDrawer(false)
    props.onSelect(v)
  }
  return (
    <header className="no-print sticky top-0 z-30 border-b border-border bg-background">
      <div className="mx-auto flex h-14 w-full max-w-[1280px] items-center gap-1 px-3 md:px-7">
        <Button variant="ghost" size="icon" className="md:hidden" onClick={() => setDrawer(true)} aria-label={t('Open navigation')}>
          <Menu aria-hidden />
        </Button>
        <Brand onClick={() => select('overview')} />
        <nav aria-label={t('Dashboard views')} className="ml-3 hidden items-center md:flex">
          {TOP_NAV_ITEMS.map(({ key, label, icon: Icon }) => (
            <button key={key} type="button" onClick={() => select(key)} aria-current={key === props.view ? 'page' : undefined} className={barLink(key === props.view)} title={t(label)}>
              <Icon className="size-4 lg:hidden" aria-hidden />
              <span className="sr-only lg:not-sr-only">{t(label)}</span>
              {key === 'ai-coach' && props.aiConfigured && <span className="size-1.5 rounded-full bg-primary" aria-hidden />}
            </button>
          ))}
          <GroupMenus view={props.view} onSelect={select} />
        </nav>
        <div className="ml-auto flex items-center gap-1">
          <LanguageMenu onSelect={props.onSelectLang} busy={props.langBusy} />
          <Button
            variant="ghost"
            size="icon"
            aria-pressed={props.dark}
            aria-label={t('Dark')}
            title={t('Dark')}
            onClick={() => props.onSetDark(!props.dark)}
          >
            {props.dark ? <Moon aria-hidden /> : <Sun aria-hidden />}
          </Button>
          <SourceBadge sample={isSample} onClick={() => select('settings-general')} />
        </div>
      </div>
      {isSample && (
        <div className="border-t border-border bg-muted py-1.5 text-[12px] text-muted-foreground">
          <div className="mx-auto max-w-[1280px] px-4 md:px-7">
            {props.serverReachable
              ? t('Sample mode active — write actions are disabled. Switch back to Local data in Settings to edit.')
              : t('Standalone preview — connect to the Hexplate server for live data and write actions.')}
          </div>
        </div>
      )}
      <Sheet open={drawer} onOpenChange={setDrawer}>
        <SheetContent side="left" className="w-[300px] max-w-[85vw] gap-0 border-border bg-background p-0 shadow-none">
          <SheetTitle className="sr-only">{t('Navigation')}</SheetTitle>
          <SheetDescription className="sr-only">{t('Dashboard views')}</SheetDescription>
          <div className="flex h-14 shrink-0 items-center border-b border-border px-5">
            <Brand onClick={() => select('overview')} />
          </div>
          <MobileNavTree view={props.view} onSelect={select} aiConfigured={props.aiConfigured} />
        </SheetContent>
      </Sheet>
    </header>
  )
}

export function PageHeader(props: {
  title: string
  lede: string
  showFilters: boolean
  range: RangeKey
  onRange: (r: RangeKey) => void
  split: SplitFilter
  onSplit: (s: SplitFilter) => void
}) {
  const { t } = useI18n()
  return (
    <div className="no-print mx-auto flex w-full max-w-[1280px] flex-wrap items-end gap-x-6 gap-y-3 px-4 pt-6 pb-1 md:px-7 md:pt-8">
      <div className="min-w-0 flex-1 basis-72">
        <h1 className="text-[24px] leading-tight font-semibold tracking-tight">{props.title}</h1>
        <p className="mt-1 max-w-[62ch] text-[13px] text-muted-foreground">{props.lede}</p>
      </div>
      {props.showFilters && (
        <div className="flex w-full items-center gap-2 sm:w-auto">
          <ToggleGroup
            type="single"
            value={props.range}
            onValueChange={(v) => v && props.onRange(v as RangeKey)}
            variant="outline"
            size="sm"
            spacing={0}
            aria-label={t('Date range')}
            className="shrink-0"
          >
            {RANGES.map((r) => (
              <ToggleGroupItem key={r.key} value={r.key} className="px-3 data-[state=on]:bg-foreground data-[state=on]:text-background">
                {r.label}
              </ToggleGroupItem>
            ))}
          </ToggleGroup>
          <Select value={props.split} onValueChange={(v) => props.onSplit(v as SplitFilter)}>
            <SelectTrigger size="sm" className="ml-auto w-[140px] sm:ml-0" aria-label={t('Training split filter')}>
              <SelectValue />
            </SelectTrigger>
            <SelectContent align="end">
              {SPLITS.map((s) => (
                <SelectItem key={s.key} value={s.key}>
                  {t(s.label)}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
      )}
    </div>
  )
}
