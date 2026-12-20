//! Browse emoji: every emoji EmojiPop knows, with its names, searchable, and where emoji can be
//! hidden from suggestions or suggested first (spec: design/emoji-browser.md).

use crate::emojidraw::{color, rect};
use crate::{data, settings};
use std::cell::RefCell;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::D2D1_ROUNDED_RECT;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::Memory::*;
use windows::Win32::System::Ole::CF_UNICODETEXT;
use windows::Win32::UI::Controls::*;
use windows::Win32::UI::HiDpi::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;
use windows::core::*;

const ID_SEARCH: i32 = 301;
const ID_CATEGORY: i32 = 302;
const ID_COUNT: i32 = 303;
const ID_GRID: i32 = 304;
const ID_BIG: i32 = 305;
const ID_DESC: i32 = 306;
const ID_NAMES: i32 = 307;
const ID_TAGS: i32 = 308;
const ID_COPY: i32 = 309;
const ID_HIDE: i32 = 310;
const ID_ADDNAME: i32 = 311;
const ID_STATUS: i32 = 312;
const ID_FOOTER: i32 = 313;
const ID_SHOWALL: i32 = 314;
const ID_PREFER: i32 = 315;
const TIMER_STATUS: usize = 1;
const WM_APP_REFRESH: u32 = WM_APP + 50;

// Sizes in DIPs.
const W: i32 = 780;
const H: i32 = 580;
const MARGIN: i32 = 16;
const PANE: i32 = 240;
const CELL: i32 = 44;
const HEADER: i32 = 34;

#[derive(Clone)]
enum Line {
    Header(String),
    /// `count` cells starting at `start` in `list`.
    Cells { start: usize, count: usize },
}

#[derive(Default)]
struct State {
    hwnd: isize,
    grid: isize,
    tip: isize,
    font: isize,
    bold: isize,
    /// Indexes into the emoji list, in display order.
    list: Vec<usize>,
    lines: Vec<(i32, Line)>,
    content_h: i32,
    cols: usize,
    scroll: i32,
    sel: Option<usize>,
    hover: Option<usize>,
    grid_focus: bool,
}

thread_local! {
    static ST: RefCell<State> = RefCell::new(State::default());
    /// Kept apart from ST so sizes can be computed while ST is borrowed.
    static DPI: std::cell::Cell<u32> = const { std::cell::Cell::new(96) };
}

fn hw(v: isize) -> HWND {
    HWND(v as *mut _)
}

pub fn hwnd() -> Option<HWND> {
    let h = ST.with_borrow(|s| s.hwnd);
    (h != 0).then(|| hw(h))
}

fn item(id: i32) -> HWND {
    unsafe { GetDlgItem(hwnd(), id).unwrap_or_default() }
}

fn px(v: i32) -> i32 {
    v * DPI.get().max(96) as i32 / 96
}

fn send(h: HWND, msg: u32, wp: usize, lp: isize) -> isize {
    unsafe { SendMessageW(h, msg, Some(WPARAM(wp)), Some(LPARAM(lp))).0 }
}

fn set_text(h: HWND, t: &str) {
    unsafe {
        let _ = SetWindowTextW(h, &HSTRING::from(t));
    }
}

fn text_of(h: HWND) -> String {
    unsafe {
        let n = GetWindowTextLengthW(h);
        let mut buf = vec![0u16; n as usize + 1];
        let got = GetWindowTextW(h, &mut buf);
        String::from_utf16_lossy(&buf[..got as usize])
    }
}

fn thousands(n: usize) -> String {
    let s = n.to_string();
    let mut out = String::new();
    for (i, c) in s.chars().enumerate() {
        if i > 0 && (s.len() - i) % 3 == 0 {
            out.push(',');
        }
        out.push(c);
    }
    out
}

fn sentence(s: &str) -> String {
    let mut c = s.chars();
    match c.next() {
        Some(f) => f.to_uppercase().chain(c).collect(),
        None => String::new(),
    }
}

/// Settings the window draws with.
struct View {
    tone: u8,
    trigger: char,
    hidden: Vec<String>,
    preferred: Vec<String>,
}

fn view() -> View {
    let s = settings::get().lock().unwrap();
    View { tone: s.skin_tone, trigger: s.trigger_char(), hidden: s.hidden.clone(), preferred: s.preferred.clone() }
}

/// Category menu: All, the gemoji categories, then these two.
fn preferred_category() -> usize {
    data::categories(crate::db()).len() + 1
}

fn hidden_category() -> usize {
    preferred_category() + 1
}

// ---------------------------------------------------------------- model

/// Rebuilds the list for the search box and category menu, keeping the selected emoji if it's
/// still shown.
fn refresh() {
    let db = crate::db();
    let query = text_of(item(ID_SEARCH));
    let cat = send(item(ID_CATEGORY), CB_GETCURSEL, 0, 0).max(0) as usize;
    let cats = data::categories(db);
    let v = view();
    let searching = !query.trim().trim_matches(v.trigger).trim().is_empty();
    let base: Vec<usize> = if searching {
        data::browse(db, &query.replace(v.trigger, " "))
    } else {
        (0..db.len()).collect()
    };
    let keep = |i: &usize| match cat {
        0 => true,
        c if c <= cats.len() => db[*i].category == cats[c - 1],
        c if c == cats.len() + 1 => data::in_list(&db[*i], &v.preferred),
        _ => data::is_hidden(&db[*i], &v.hidden),
    };
    let list: Vec<usize> = base.into_iter().filter(keep).collect();
    let prev = ST.with_borrow(|s| s.sel.and_then(|i| s.list.get(i).copied()));
    ST.with_borrow_mut(|s| {
        s.list = list;
        s.sel = if s.list.is_empty() { None } else { Some(prev.and_then(|p| s.list.iter().position(|&x| x == p)).unwrap_or(0)) };
        s.scroll = 0;
    });
    let n = ST.with_borrow(|s| s.list.len());
    let count = if searching {
        if n == 1 { "1 result".to_owned() } else { format!("{} results", thousands(n)) }
    } else {
        format!("{} emoji", thousands(n))
    };
    set_text(item(ID_COUNT), &count);
    layout_grid(!searching && cat == 0);
    ensure_visible();
    update_details();
    update_footer();
}

/// Lays the list out in rows for the grid's current width; headings only for the full list.
fn layout_grid(headings: bool) {
    let db = crate::db();
    let mut r = RECT::default();
    unsafe {
        let _ = GetClientRect(item(ID_GRID), &mut r);
    }
    let cell = px(CELL);
    let cols = ((r.right - px(8)) / cell).max(1) as usize;
    ST.with_borrow_mut(|s| {
        s.cols = cols;
        s.lines.clear();
        let mut y = px(4);
        let mut i = 0;
        while i < s.list.len() {
            if headings && (i == 0 || db[s.list[i]].category != db[s.list[i - 1]].category) {
                s.lines.push((y, Line::Header(db[s.list[i]].category.clone())));
                y += px(HEADER);
            }
            let cat = &db[s.list[i]].category;
            let mut count = 0;
            while i + count < s.list.len() && count < cols && (!headings || db[s.list[i + count]].category == *cat) {
                count += 1;
            }
            s.lines.push((y, Line::Cells { start: i, count }));
            y += cell;
            i += count;
        }
        s.content_h = y + px(8);
    });
    update_scrollbar();
}

fn update_scrollbar() {
    let grid = item(ID_GRID);
    let mut r = RECT::default();
    unsafe {
        let _ = GetClientRect(grid, &mut r);
    }
    let (content, scroll) = ST.with_borrow(|s| (s.content_h, s.scroll));
    let max_scroll = (content - r.bottom).max(0);
    let scroll = scroll.clamp(0, max_scroll);
    ST.with_borrow_mut(|s| s.scroll = scroll);
    let si = SCROLLINFO {
        cbSize: std::mem::size_of::<SCROLLINFO>() as u32,
        fMask: SIF_RANGE | SIF_PAGE | SIF_POS,
        nMin: 0,
        nMax: content.max(1) - 1,
        nPage: r.bottom.max(0) as u32,
        nPos: scroll,
        nTrackPos: 0,
    };
    unsafe {
        SetScrollInfo(grid, SB_VERT, &si, true);
        let _ = InvalidateRect(Some(grid), None, false);
    }
}

/// Where cell `i` of the list is: its rect in content coordinates.
fn cell_rect(s: &State, i: usize) -> Option<RECT> {
    let cell = px(CELL);
    s.lines.iter().find_map(|(y, l)| match l {
        Line::Cells { start, count } if (*start..start + count).contains(&i) => {
            let x = px(4) + (i - start) as i32 * cell;
            Some(RECT { left: x, top: *y, right: x + cell, bottom: y + cell })
        }
        _ => None,
    })
}

fn hit(x: i32, y: i32) -> Option<usize> {
    ST.with_borrow(|s| {
        let cy = y + s.scroll;
        let cell = px(CELL);
        s.lines.iter().find_map(|(ly, l)| match l {
            Line::Cells { start, count } if cy >= *ly && cy < ly + cell => {
                let col = (x - px(4)).div_euclid(cell);
                (col >= 0 && (col as usize) < *count).then(|| start + col as usize)
            }
            _ => None,
        })
    })
}

fn ensure_visible() {
    let grid = item(ID_GRID);
    let mut r = RECT::default();
    unsafe {
        let _ = GetClientRect(grid, &mut r);
    }
    ST.with_borrow_mut(|s| {
        let Some(c) = s.sel.and_then(|i| cell_rect(s, i)) else { return };
        // Keep the category heading above the first row in view too.
        let top = if c.top <= px(HEADER) + px(4) { 0 } else { c.top - px(4) };
        if top < s.scroll {
            s.scroll = top;
        } else if c.bottom + px(4) > s.scroll + r.bottom {
            s.scroll = c.bottom + px(4) - r.bottom;
        }
    });
    update_scrollbar();
}

fn selected() -> Option<usize> {
    ST.with_borrow(|s| s.sel.and_then(|i| s.list.get(i).copied()))
}

fn select(i: usize) {
    ST.with_borrow_mut(|s| {
        if !s.list.is_empty() {
            s.sel = Some(i.min(s.list.len() - 1));
        }
    });
    ensure_visible();
    update_details();
}

/// Arrow-key movement in the grid: rows follow the layout, so Up/Down keep the column.
fn move_sel(key: VIRTUAL_KEY) {
    let target = ST.with_borrow(|s| {
        let n = s.list.len();
        let cur = s.sel?;
        let row_of = |i: usize| s.lines.iter().position(|(_, l)| matches!(l, Line::Cells { start, count } if (*start..start + count).contains(&i)));
        let rows: Vec<(usize, usize)> =
            s.lines.iter().filter_map(|(_, l)| if let Line::Cells { start, count } = l { Some((*start, *count)) } else { None }).collect();
        let li = row_of(cur)?;
        let (start, _) = match &s.lines[li].1 {
            Line::Cells { start, count } => (*start, *count),
            _ => return None,
        };
        let col = cur - start;
        let ri = rows.iter().position(|(st, _)| *st == start)?;
        let page = 6;
        let to_row = |r: usize| {
            let (st, c) = rows[r];
            st + col.min(c - 1)
        };
        Some(match key {
            VK_LEFT => cur.saturating_sub(1),
            VK_RIGHT => (cur + 1).min(n - 1),
            VK_UP if ri > 0 => to_row(ri - 1),
            VK_DOWN if ri + 1 < rows.len() => to_row(ri + 1),
            VK_PRIOR => to_row(ri.saturating_sub(page)),
            VK_NEXT => to_row((ri + page).min(rows.len() - 1)),
            VK_HOME => 0,
            VK_END => n - 1,
            _ => cur,
        })
    });
    if let Some(t) = target {
        select(t);
    }
}

// ---------------------------------------------------------------- actions

fn glyph(i: usize) -> String {
    data::with_skin_tone(&crate::db()[i], view().tone)
}

fn copy_selected() {
    let Some(i) = selected() else { return };
    let text: Vec<u16> = glyph(i).encode_utf16().chain([0]).collect();
    let Some(owner) = hwnd() else { return };
    unsafe {
        if OpenClipboard(Some(owner)).is_err() {
            return;
        }
        let _ = EmptyClipboard();
        let bytes = text.len() * 2;
        if let Ok(g) = GlobalAlloc(GMEM_MOVEABLE, bytes) {
            let p = GlobalLock(g) as *mut u16;
            if p.is_null() {
                let _ = GlobalFree(Some(g));
            } else {
                std::ptr::copy_nonoverlapping(text.as_ptr(), p, text.len());
                let _ = GlobalUnlock(g);
                if SetClipboardData(CF_UNICODETEXT.0 as u32, Some(HANDLE(g.0))).is_err() {
                    let _ = GlobalFree(Some(g));
                }
            }
        }
        let _ = CloseClipboard();
        set_text(item(ID_STATUS), "Copied");
        SetTimer(Some(owner), TIMER_STATUS, 2000, None);
    }
}

fn toggle_hidden() {
    let Some(i) = selected() else { return };
    let name = crate::db()[i].name().to_owned();
    {
        let mut s = settings::get().lock().unwrap();
        let hide = !s.hidden.iter().any(|h| *h == name);
        s.set_hidden(&name, hide);
    }
    settings::save();
    after_list_change();
}

fn toggle_preferred() {
    let Some(i) = selected() else { return };
    let name = crate::db()[i].name().to_owned();
    {
        let mut s = settings::get().lock().unwrap();
        let on = !s.preferred.iter().any(|p| *p == name);
        s.set_preferred(&name, on);
    }
    settings::save();
    after_list_change();
}

/// After hiding or preferring: in the Hidden and Suggested first categories the emoji can leave the
/// list; elsewhere it just redraws (faded, or with its star).
fn after_list_change() {
    let cat = send(item(ID_CATEGORY), CB_GETCURSEL, 0, 0) as usize;
    if cat == hidden_category() || cat == preferred_category() {
        refresh();
    } else {
        update_details();
        update_footer();
        unsafe {
            let _ = InvalidateRect(Some(item(ID_GRID)), None, false);
        }
    }
}

fn show_all_again() {
    let n = settings::get().lock().unwrap().hidden.len();
    if n == 0 {
        return;
    }
    let q = if n == 1 { "Show the 1 hidden emoji again?".to_owned() } else { format!("Show all {n} hidden emoji again?") };
    unsafe {
        if MessageBoxW(hwnd(), &HSTRING::from(q), w!("EmojiPop"), MB_OKCANCEL | MB_ICONQUESTION) != IDOK {
            return;
        }
    }
    settings::get().lock().unwrap().hidden.clear();
    settings::save();
    refresh();
}

fn update_details() {
    let db = crate::db();
    let v = view();
    let sel = selected();
    let t = v.trigger;
    match sel {
        Some(i) => {
            let e = &db[i];
            set_text(item(ID_DESC), &sentence(&e.description));
            let mut names = format!("{t}{}{t}", e.aliases[0]);
            if e.aliases.len() > 1 {
                let rest: Vec<String> = e.aliases[1..].iter().map(|a| format!("{t}{a}{t}")).collect();
                names += &format!("\nAlso {}", rest.join("  "));
            }
            set_text(item(ID_NAMES), &names);
            set_text(item(ID_TAGS), &if e.tags.is_empty() { String::new() } else { e.tags.join(", ") });
            let hidden = data::is_hidden(e, &v.hidden);
            set_text(item(ID_HIDE), if hidden { "Show in suggestions" } else { "Hide from suggestions" });
            let preferred = data::in_list(e, &v.preferred);
            set_text(item(ID_PREFER), if preferred { "Don't suggest first" } else { "Suggest first" });
        }
        None => {
            for id in [ID_DESC, ID_NAMES, ID_TAGS] {
                set_text(item(id), "");
            }
        }
    }
    unsafe {
        for id in [ID_COPY, ID_PREFER, ID_HIDE, ID_ADDNAME] {
            let _ = EnableWindow(item(id), sel.is_some());
        }
        let _ = InvalidateRect(Some(item(ID_BIG)), None, false);
        let _ = InvalidateRect(Some(item(ID_GRID)), None, false);
    }
}

fn update_footer() {
    let n = settings::get().lock().unwrap().hidden.len();
    let t = match n {
        0 => "Hidden emoji are never suggested. Select one and choose Hide to hide it.".to_owned(),
        1 => "Hidden emoji are never suggested. 1 hidden.".to_owned(),
        n => format!("Hidden emoji are never suggested. {n} hidden."),
    };
    set_text(item(ID_FOOTER), &t);
    unsafe {
        let _ = ShowWindow(item(ID_SHOWALL), if n > 0 { SW_SHOW } else { SW_HIDE });
    }
}

// ---------------------------------------------------------------- drawing

fn paint_grid(hwnd: HWND) {
    unsafe {
        let mut ps = PAINTSTRUCT::default();
        let hdc = BeginPaint(hwnd, &mut ps);
        let mut r = RECT::default();
        let _ = GetClientRect(hwnd, &mut r);
        let db = crate::db();
        let v = view();
        let bg = GetSysColor(COLOR_WINDOW);
        let ink = GetSysColor(COLOR_WINDOWTEXT);
        let muted = GetSysColor(COLOR_GRAYTEXT);
        let hi = GetSysColor(COLOR_HIGHLIGHT);
        let query = text_of(item(ID_SEARCH));
        ST.with_borrow(|s| {
            crate::emojidraw::paint(hdc, r, |c| {
                if let Some(b) = c.brush(color(bg, 1.0)) {
                    c.t.FillRectangle(&rect(0.0, 0.0, r.right as f32, r.bottom as f32), &b);
                }
                if s.list.is_empty() {
                    let cat = send(item(ID_CATEGORY), CB_GETCURSEL, 0, 0) as usize;
                    let msg = if !query.trim().is_empty() {
                        format!("No emoji match “{}”.", query.trim())
                    } else if cat == preferred_category() {
                        "No emoji are suggested first.".to_owned()
                    } else {
                        "No hidden emoji.".to_owned()
                    };
                    c.text(&msg, rect(px(16) as f32, px(16) as f32, r.right as f32, px(48) as f32), px(14) as f32, color(muted, 1.0));
                    return;
                }
                let cell = px(CELL) as f32;
                for (y, line) in &s.lines {
                    let top = (*y - s.scroll) as f32;
                    if top > r.bottom as f32 || top + cell < 0.0 {
                        continue;
                    }
                    match line {
                        Line::Header(name) => {
                            c.text(name, rect(px(8) as f32, top + px(8) as f32, r.right as f32, top + px(HEADER) as f32), px(13) as f32, color(muted, 1.0));
                        }
                        Line::Cells { start, count } => {
                            for k in 0..*count {
                                let i = start + k;
                                let e = &db[s.list[i]];
                                let x = (px(4) + k as i32 * px(CELL)) as f32;
                                let cr = rect(x + 2.0, top + 2.0, x + cell - 2.0, top + cell - 2.0);
                                let rr = D2D1_ROUNDED_RECT { rect: cr, radiusX: px(8) as f32, radiusY: px(8) as f32 };
                                if s.sel == Some(i) {
                                    if let Some(b) = c.brush(color(hi, if s.grid_focus { 0.22 } else { 0.12 })) {
                                        c.t.FillRoundedRectangle(&rr, &b);
                                    }
                                    if s.grid_focus {
                                        if let Some(b) = c.brush(color(hi, 1.0)) {
                                            c.t.DrawRoundedRectangle(&rr, &b, px(2) as f32, None);
                                        }
                                    }
                                } else if s.hover == Some(i) {
                                    if let Some(b) = c.brush(color(ink, 0.06)) {
                                        c.t.FillRoundedRectangle(&rr, &b);
                                    }
                                }
                                c.emoji(&data::with_skin_tone(e, v.tone), rect(x, top, x + cell, top + cell), cell * 0.6);
                                if data::in_list(e, &v.preferred) {
                                    // A small gold star: suggested first.
                                    let (sx, sy) = (x + cell - px(15) as f32, top + cell - px(17) as f32);
                                    c.text("★", rect(sx, sy, sx + px(14) as f32, sy + px(16) as f32), px(11) as f32, color(0x0000B4FF, 1.0));
                                }
                                if data::is_hidden(e, &v.hidden) {
                                    // Faded, with a small "not suggested" mark.
                                    let fade = rect(x + 4.0, top + 4.0, x + cell - 4.0, top + cell - 4.0);
                                    if let Some(b) = c.brush(color(bg, 0.65)) {
                                        c.t.FillRectangle(&fade, &b);
                                    }
                                    if let Some(b) = c.brush(color(muted, 1.0)) {
                                        let (cx, cy, rad) = (x + cell - px(11) as f32, top + cell - px(11) as f32, px(5) as f32);
                                        let ell = windows::Win32::Graphics::Direct2D::D2D1_ELLIPSE {
                                            point: windows_numerics::Vector2 { X: cx, Y: cy },
                                            radiusX: rad,
                                            radiusY: rad,
                                        };
                                        if let Some(w) = c.brush(color(bg, 1.0)) {
                                            c.t.FillEllipse(&ell, &w);
                                        }
                                        c.t.DrawEllipse(&ell, &b, 1.25, None);
                                        let d = rad * 0.7;
                                        c.t.DrawLine(
                                            windows_numerics::Vector2 { X: cx - d, Y: cy + d },
                                            windows_numerics::Vector2 { X: cx + d, Y: cy - d },
                                            &b,
                                            1.25,
                                            None,
                                        );
                                    }
                                }
                            }
                        }
                    }
                }
            });
        });
        let _ = EndPaint(hwnd, &ps);
    }
}

fn draw_big(di: &DRAWITEMSTRUCT) {
    let r = di.rcItem;
    let sel = selected();
    let bg = unsafe { GetSysColor(COLOR_WINDOW) };
    let tone = view().tone;
    crate::emojidraw::paint(di.hDC, r, |c| {
        if let Some(b) = c.brush(color(bg, 1.0)) {
            unsafe { c.t.FillRectangle(&rect(r.left as f32, r.top as f32, r.right as f32, r.bottom as f32), &b) };
        }
        if let Some(i) = sel {
            let h = (r.bottom - r.top) as f32;
            let g = data::with_skin_tone(&crate::db()[i], tone);
            c.emoji(&g, rect(r.left as f32, r.top as f32, r.left as f32 + h * 1.2, r.bottom as f32), h * 0.78);
        }
    });
}

// ---------------------------------------------------------------- windows

unsafe extern "system" fn grid_proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_PAINT => {
            paint_grid(hwnd);
            LRESULT(0)
        }
        WM_ERASEBKGND => LRESULT(1),
        WM_GETDLGCODE => LRESULT((DLGC_WANTARROWS | DLGC_WANTCHARS) as isize),
        WM_SETFOCUS | WM_KILLFOCUS => {
            ST.with_borrow_mut(|s| s.grid_focus = msg == WM_SETFOCUS);
            unsafe {
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
            LRESULT(0)
        }
        WM_LBUTTONDOWN | WM_LBUTTONDBLCLK => {
            unsafe {
                let _ = SetFocus(Some(hwnd));
            }
            let (x, y) = ((lp.0 & 0xFFFF) as i16 as i32, ((lp.0 >> 16) & 0xFFFF) as i16 as i32);
            if let Some(i) = hit(x, y) {
                select(i);
                if msg == WM_LBUTTONDBLCLK {
                    copy_selected();
                }
            }
            LRESULT(0)
        }
        WM_MOUSEMOVE => {
            let (x, y) = ((lp.0 & 0xFFFF) as i16 as i32, ((lp.0 >> 16) & 0xFFFF) as i16 as i32);
            let h = hit(x, y);
            let changed = ST.with_borrow_mut(|s| std::mem::replace(&mut s.hover, h) != h);
            if changed {
                unsafe {
                    let mut tme = TRACKMOUSEEVENT {
                        cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32,
                        dwFlags: TME_LEAVE,
                        hwndTrack: hwnd,
                        dwHoverTime: 0,
                    };
                    let _ = TrackMouseEvent(&mut tme);
                    let tip = hw(ST.with_borrow(|s| s.tip));
                    send(tip, TTM_POP, 0, 0);
                    send(tip, TTM_UPDATE, 0, 0);
                    let _ = InvalidateRect(Some(hwnd), None, false);
                }
            }
            LRESULT(0)
        }
        WM_MOUSELEAVE => {
            ST.with_borrow_mut(|s| s.hover = None);
            unsafe {
                let _ = InvalidateRect(Some(hwnd), None, false);
            }
            LRESULT(0)
        }
        WM_NOTIFY => {
            let hdr = unsafe { &*(lp.0 as *const NMHDR) };
            if hdr.code == TTN_GETDISPINFOW {
                let di = unsafe { &mut *(lp.0 as *mut NMTTDISPINFOW) };
                let t = view().trigger;
                let text = ST
                    .with_borrow(|s| s.hover.and_then(|i| s.list.get(i).copied()))
                    .map(|i| format!("{t}{}{t}", crate::db()[i].name()))
                    .unwrap_or_default();
                let w: Vec<u16> = text.encode_utf16().take(79).chain([0]).collect();
                di.szText[..w.len()].copy_from_slice(&w);
                di.lpszText = PWSTR(di.szText.as_mut_ptr());
            }
            LRESULT(0)
        }
        WM_MOUSEWHEEL => {
            let delta = ((wp.0 >> 16) & 0xFFFF) as i16 as i32;
            ST.with_borrow_mut(|s| s.scroll -= delta * px(CELL) * 3 / 120);
            update_scrollbar();
            LRESULT(0)
        }
        WM_VSCROLL => {
            let mut r = RECT::default();
            unsafe {
                let _ = GetClientRect(hwnd, &mut r);
            }
            let code = SCROLLBAR_COMMAND((wp.0 & 0xFFFF) as i32);
            let mut si = SCROLLINFO { cbSize: std::mem::size_of::<SCROLLINFO>() as u32, fMask: SIF_ALL, ..Default::default() };
            unsafe {
                let _ = GetScrollInfo(hwnd, SB_VERT, &mut si);
            }
            ST.with_borrow_mut(|s| {
                s.scroll = match code {
                    SB_LINEUP => s.scroll - px(CELL),
                    SB_LINEDOWN => s.scroll + px(CELL),
                    SB_PAGEUP => s.scroll - r.bottom,
                    SB_PAGEDOWN => s.scroll + r.bottom,
                    SB_THUMBTRACK | SB_THUMBPOSITION => si.nTrackPos,
                    SB_TOP => 0,
                    SB_BOTTOM => s.content_h,
                    _ => s.scroll,
                }
            });
            update_scrollbar();
            LRESULT(0)
        }
        WM_KEYDOWN => {
            let vk = VIRTUAL_KEY(wp.0 as u16);
            let ctrl = unsafe { GetKeyState(VK_CONTROL.0 as i32) } < 0;
            match vk {
                VK_LEFT | VK_RIGHT | VK_UP | VK_DOWN | VK_PRIOR | VK_NEXT | VK_HOME | VK_END => move_sel(vk),
                VK_DELETE | VK_BACK => toggle_hidden(),
                VK_C if ctrl => copy_selected(),
                _ => {}
            }
            LRESULT(0)
        }
        WM_SIZE => {
            let tip = hw(ST.with_borrow(|s| s.tip));
            let mut r = RECT::default();
            unsafe {
                let _ = GetClientRect(hwnd, &mut r);
            }
            let mut ti = TTTOOLINFOW {
                cbSize: std::mem::size_of::<TTTOOLINFOW>() as u32,
                hwnd,
                uId: 1,
                rect: r,
                ..Default::default()
            };
            send(tip, TTM_NEWTOOLRECTW, 0, &mut ti as *mut _ as isize);
            unsafe { DefWindowProcW(hwnd, msg, wp, lp) }
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}

fn make_fonts(dpi: u32) -> (isize, isize) {
    unsafe {
        let mut ncm = NONCLIENTMETRICSW { cbSize: std::mem::size_of::<NONCLIENTMETRICSW>() as u32, ..Default::default() };
        let _ = SystemParametersInfoForDpi(SPI_GETNONCLIENTMETRICS.0, ncm.cbSize, Some(&mut ncm as *mut _ as *mut _), 0, dpi);
        let mut lf = ncm.lfMessageFont;
        let font = CreateFontIndirectW(&lf).0 as isize;
        lf.lfHeight = lf.lfHeight * 4 / 3;
        lf.lfWeight = 600;
        (font, CreateFontIndirectW(&lf).0 as isize)
    }
}

fn control(parent: HWND, class: PCWSTR, text: &str, style: WINDOW_STYLE, ex: WINDOW_EX_STYLE, id: i32) -> HWND {
    unsafe {
        let c = CreateWindowExW(
            ex,
            class,
            &HSTRING::from(text),
            WS_CHILD | WS_VISIBLE | style,
            0,
            0,
            10,
            10,
            Some(parent),
            Some(HMENU(id as isize as *mut _)),
            None,
            None,
        )
        .unwrap_or_default();
        let (font, bold) = ST.with_borrow(|s| (s.font, s.bold));
        send(c, WM_SETFONT, if id == ID_DESC { bold } else { font } as usize, 1);
        c
    }
}

fn build(hwnd: HWND) {
    let none = WINDOW_EX_STYLE(0);
    let push = WINDOW_STYLE(BS_PUSHBUTTON as u32) | WS_TABSTOP;
    unsafe {
        let search = control(hwnd, w!("EDIT"), "", WINDOW_STYLE(ES_AUTOHSCROLL as u32) | WS_TABSTOP, WS_EX_CLIENTEDGE, ID_SEARCH);
        let cue = HSTRING::from("Search emoji");
        send(search, EM_SETCUEBANNER, 1, cue.as_ptr() as isize);
        let combo = control(hwnd, w!("COMBOBOX"), "", WINDOW_STYLE(CBS_DROPDOWNLIST as u32) | WS_VSCROLL | WS_TABSTOP, none, ID_CATEGORY);
        let mut items = vec!["All".to_owned()];
        items.extend(data::categories(crate::db()).into_iter().map(str::to_owned));
        items.push("Suggested first".to_owned());
        items.push("Hidden".to_owned());
        for t in items {
            let w: Vec<u16> = t.encode_utf16().chain([0]).collect();
            send(combo, CB_ADDSTRING, 0, w.as_ptr() as isize);
        }
        send(combo, CB_SETCURSEL, 0, 0);
        control(hwnd, w!("STATIC"), "", WINDOW_STYLE(0x2) /* SS_RIGHT */, none, ID_COUNT);
        let grid = control(hwnd, w!("EmojiPopGrid"), "Emoji", WS_TABSTOP | WS_VSCROLL | WS_BORDER, WINDOW_EX_STYLE(0), ID_GRID);
        control(hwnd, w!("STATIC"), "", WINDOW_STYLE(0x0D), none, ID_BIG); // SS_OWNERDRAW
        control(hwnd, w!("STATIC"), "", WINDOW_STYLE(0), none, ID_DESC);
        control(hwnd, w!("STATIC"), "", WINDOW_STYLE(0), none, ID_NAMES);
        control(hwnd, w!("STATIC"), "", WINDOW_STYLE(0), none, ID_TAGS);
        control(hwnd, w!("BUTTON"), "Copy emoji", push, none, ID_COPY);
        control(hwnd, w!("BUTTON"), "Suggest first", push, none, ID_PREFER);
        control(hwnd, w!("BUTTON"), "Hide from suggestions", push, none, ID_HIDE);
        control(hwnd, w!("BUTTON"), "Add a name…", push, none, ID_ADDNAME);
        control(hwnd, w!("STATIC"), "", WINDOW_STYLE(0), none, ID_STATUS);
        control(hwnd, w!("STATIC"), "", WINDOW_STYLE(0x4000) /* SS_ENDELLIPSIS */, none, ID_FOOTER);
        control(hwnd, w!("BUTTON"), "Show all again", push, none, ID_SHOWALL);

        // Tooltip with the hovered emoji's shortcode.
        let tip = CreateWindowExW(
            WS_EX_TOPMOST,
            TOOLTIPS_CLASSW,
            None,
            WINDOW_STYLE(TTS_NOPREFIX | TTS_ALWAYSTIP),
            0,
            0,
            0,
            0,
            Some(hwnd),
            None,
            None,
            None,
        )
        .unwrap_or_default();
        let mut ti = TTTOOLINFOW {
            cbSize: std::mem::size_of::<TTTOOLINFOW>() as u32,
            uFlags: TTF_SUBCLASS,
            hwnd: grid,
            uId: 1,
            lpszText: PWSTR(-1isize as *mut u16), // LPSTR_TEXTCALLBACKW
            ..Default::default()
        };
        let _ = GetClientRect(grid, &mut ti.rect);
        send(tip, TTM_ADDTOOLW, 0, &mut ti as *mut _ as isize);
        ST.with_borrow_mut(|s| {
            s.grid = grid.0 as isize;
            s.tip = tip.0 as isize;
        });
    }
}

/// Places the controls for the client size `w`×`h` (pixels).
fn place(w: i32, h: i32) {
    let m = px(MARGIN);
    let pane = px(PANE);
    let gap = px(12);
    let mv = |id: i32, x: i32, y: i32, cw: i32, ch: i32| unsafe {
        let _ = MoveWindow(item(id), x, y, cw, ch, true);
    };
    let top = m;
    mv(ID_SEARCH, m, top, px(300), px(28));
    mv(ID_CATEGORY, m + px(310), top + px(1), px(190), px(300));
    mv(ID_COUNT, m + px(510), top + px(5), w - m - (m + px(510)), px(20));
    let gy = top + px(28) + gap;
    let footer_h = px(30);
    let gh = h - gy - gap - footer_h - m;
    let px0 = w - m - pane;
    mv(ID_GRID, m, gy, px0 - m - gap, gh);
    let mut y = gy;
    mv(ID_BIG, px0, y, pane, px(84));
    y += px(92);
    mv(ID_DESC, px0, y, pane, px(46));
    y += px(50);
    mv(ID_NAMES, px0, y, pane, px(64));
    y += px(68);
    mv(ID_TAGS, px0, y, pane, px(40));
    y += px(48);
    mv(ID_COPY, px0, y, pane, px(30));
    y += px(36);
    mv(ID_PREFER, px0, y, pane, px(30));
    y += px(36);
    mv(ID_HIDE, px0, y, pane, px(30));
    y += px(36);
    mv(ID_ADDNAME, px0, y, pane, px(30));
    y += px(38);
    mv(ID_STATUS, px0, y, pane, px(20));
    let fy = h - m - footer_h;
    mv(ID_FOOTER, m, fy + px(6), w - m * 2 - px(140), px(20));
    mv(ID_SHOWALL, w - m - px(128), fy, px(128), footer_h);
}

unsafe extern "system" fn wndproc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_CREATE => {
            ST.with_borrow_mut(|s| s.hwnd = hwnd.0 as isize);
            build(hwnd);
            LRESULT(0)
        }
        WM_SIZE => {
            let (w, h) = ((lp.0 & 0xFFFF) as i32, ((lp.0 >> 16) & 0xFFFF) as i32);
            if w > 0 && h > 0 {
                place(w, h);
                let headings = text_of(item(ID_SEARCH)).trim().is_empty() && send(item(ID_CATEGORY), CB_GETCURSEL, 0, 0) == 0;
                layout_grid(headings);
                ensure_visible();
            }
            LRESULT(0)
        }
        WM_GETMINMAXINFO => {
            let mm = unsafe { &mut *(lp.0 as *mut MINMAXINFO) };
            mm.ptMinTrackSize = POINT { x: px(640), y: px(500) };
            LRESULT(0)
        }
        WM_COMMAND => {
            let id = (wp.0 & 0xFFFF) as i32;
            let code = ((wp.0 >> 16) & 0xFFFF) as u32;
            match id {
                ID_SEARCH if code == EN_CHANGE => refresh(),
                ID_CATEGORY if code == CBN_SELCHANGE => refresh(),
                ID_COPY => copy_selected(),
                ID_HIDE => toggle_hidden(),
                ID_PREFER => toggle_preferred(),
                ID_ADDNAME => {
                    if let Some(i) = selected() {
                        crate::shortcuts_ui::add_emoji(hwnd, &glyph(i));
                    }
                }
                ID_SHOWALL => show_all_again(),
                // Enter: from the search box go to the results; on the grid, copy.
                1 => unsafe {
                    if GetFocus() == item(ID_GRID) {
                        copy_selected();
                    } else if GetFocus() == item(ID_SEARCH) {
                        let _ = SetFocus(Some(item(ID_GRID)));
                    }
                },
                // Esc: clear the search first, then close.
                2 => unsafe {
                    if !text_of(item(ID_SEARCH)).is_empty() {
                        set_text(item(ID_SEARCH), "");
                        let _ = SetFocus(Some(item(ID_SEARCH)));
                    } else {
                        let _ = DestroyWindow(hwnd);
                    }
                },
                _ => {}
            }
            LRESULT(0)
        }
        WM_DRAWITEM => {
            let di = unsafe { &*(lp.0 as *const DRAWITEMSTRUCT) };
            if di.CtlID == ID_BIG as u32 {
                draw_big(di);
            }
            LRESULT(1)
        }
        WM_CTLCOLORSTATIC | WM_CTLCOLORBTN => {
            let dc = HDC(wp.0 as *mut _);
            unsafe {
                SetBkMode(dc, TRANSPARENT);
                let id = GetDlgCtrlID(HWND(lp.0 as *mut _));
                if id == ID_TAGS || id == ID_COUNT || id == ID_FOOTER || id == ID_STATUS {
                    SetTextColor(dc, COLORREF(GetSysColor(COLOR_GRAYTEXT)));
                }
                LRESULT(GetSysColorBrush(COLOR_WINDOW).0 as isize)
            }
        }
        WM_TIMER if wp.0 == TIMER_STATUS => {
            unsafe {
                let _ = KillTimer(Some(hwnd), TIMER_STATUS);
            }
            set_text(item(ID_STATUS), "");
            LRESULT(0)
        }
        WM_APP_REFRESH => {
            refresh();
            LRESULT(0)
        }
        WM_DESTROY => {
            let (font, bold) = ST.with_borrow(|s| (s.font, s.bold));
            ST.with_borrow_mut(|s| *s = State::default());
            unsafe {
                let _ = DeleteObject(HGDIOBJ(font as *mut _));
                let _ = DeleteObject(HGDIOBJ(bold as *mut _));
            }
            LRESULT(0)
        }
        _ => unsafe { DefWindowProcW(hwnd, msg, wp, lp) },
    }
}

/// Something outside the window changed (skin tone, trigger, hidden or preferred list): redraw.
pub fn notify_changed() {
    if let Some(h) = hwnd() {
        unsafe {
            let _ = PostMessageW(Some(h), WM_APP_REFRESH, WPARAM(0), LPARAM(0));
        }
    }
}

/// Opens the window, or brings it forward.
pub fn show() {
    unsafe {
        if let Some(h) = hwnd() {
            let _ = ShowWindow(h, SW_RESTORE);
            let _ = SetForegroundWindow(h);
            return;
        }
        let hinst = HINSTANCE(windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap().0);
        static REGISTERED: std::sync::Once = std::sync::Once::new();
        REGISTERED.call_once(|| {
            let icc = INITCOMMONCONTROLSEX {
                dwSize: std::mem::size_of::<INITCOMMONCONTROLSEX>() as u32,
                dwICC: ICC_STANDARD_CLASSES | ICC_BAR_CLASSES,
            };
            let _ = InitCommonControlsEx(&icc);
            let wc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                lpfnWndProc: Some(wndproc),
                hInstance: hinst,
                hIcon: LoadIconW(Some(hinst), PCWSTR(1 as _)).unwrap_or_default(),
                hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
                hbrBackground: GetSysColorBrush(COLOR_WINDOW),
                lpszClassName: w!("EmojiPopBrowser"),
                ..Default::default()
            };
            RegisterClassExW(&wc);
            let gc = WNDCLASSEXW {
                cbSize: std::mem::size_of::<WNDCLASSEXW>() as u32,
                style: CS_DBLCLKS,
                lpfnWndProc: Some(grid_proc),
                hInstance: hinst,
                hCursor: LoadCursorW(None, IDC_ARROW).unwrap_or_default(),
                lpszClassName: w!("EmojiPopGrid"),
                ..Default::default()
            };
            RegisterClassExW(&gc);
        });

        let mut pt = POINT::default();
        let _ = GetCursorPos(&mut pt);
        let mon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
        let (mut dx, mut dy) = (96u32, 96u32);
        let _ = GetDpiForMonitor(mon, MDT_EFFECTIVE_DPI, &mut dx, &mut dy);
        DPI.set(dx);
        let (font, bold) = make_fonts(dx);
        ST.with_borrow_mut(|s| {
            s.font = font;
            s.bold = bold;
        });
        let style = WS_OVERLAPPEDWINDOW;
        let mut r = RECT { left: 0, top: 0, right: px(W), bottom: px(H) };
        let _ = AdjustWindowRectExForDpi(&mut r, style, false, WINDOW_EX_STYLE(0), dx);
        let (w, h) = (r.right - r.left, r.bottom - r.top);
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(mon, &mut mi);
        let work = mi.rcWork;
        let x = work.left + (work.right - work.left - w) / 2;
        let y = work.top + (work.bottom - work.top - h) / 2;
        if let Ok(h) = CreateWindowExW(
            WS_EX_CONTROLPARENT,
            w!("EmojiPopBrowser"),
            w!("Browse emoji"),
            style,
            x,
            y,
            w,
            h,
            None,
            None,
            Some(hinst),
            None,
        ) {
            refresh();
            let _ = ShowWindow(h, SW_SHOW);
            let _ = SetForegroundWindow(h);
            let _ = SetFocus(Some(item(ID_SEARCH)));
        }
    }
}
