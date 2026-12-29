import type { AccentClient } from '@/types/hexplate'

/** Keep in step with HexplateCore `Accent.swatches`: WCAG-checked Light and Dark shades. */
export const ACCENTS: { id: string; name: string; light: string; dark: string }[] = [
  { id: 'teal', name: 'Teal', light: '#1B6B75', dark: '#5BBAC6' },
  { id: 'sky', name: 'Blue', light: '#2C5E9E', dark: '#6FA6EA' },
  { id: 'violet', name: 'Purple', light: '#6E4B9E', dark: '#B292E0' },
  { id: 'pink', name: 'Pink', light: '#A83B57', dark: '#E68098' },
  { id: 'red', name: 'Red', light: '#AE332F', dark: '#E87670' },
  { id: 'orange', name: 'Orange', light: '#A84110', dark: '#F08C4B' },
  { id: 'gold', name: 'Yellow', light: '#775C11', dark: '#D4B65E' },
  { id: 'lime', name: 'Green', light: '#286E47', dark: '#6EC492' },
]

export const ACCENT_CLIENTS: { id: AccentClient; label: string }[] = [
  { id: 'phone', label: 'iPhone' },
  { id: 'watch', label: 'Apple Watch' },
  { id: 'web', label: 'Web' },
]

/** Points the palette's accent variables (index.css) at the web's pick; orange is the stylesheet's own. */
export function applyAccent(id: string | undefined): void {
  const a = ACCENTS.find((x) => x.id === id)
  let tag = document.getElementById('hexplate-accent')
  if (!a || a.id === 'orange') {
    tag?.remove()
    return
  }
  if (!tag) {
    tag = document.createElement('style')
    tag.id = 'hexplate-accent'
    document.head.appendChild(tag)
  }
  const vars = (hex: string) => `--primary: ${hex}; --ring: ${hex}; --chart-1: ${hex};`
  tag.textContent = `:root { ${vars(a.light)} } .dark { ${vars(a.dark)} }`
}
