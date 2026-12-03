// MyPayroll-System-V2.0 · xlsx-export.js — Excel downloads (SheetJS, loaded on demand)
// v2026.12.03: xlsx-js-style (SheetJS 0.18.5 with cell styles) so reports can carry row colours; same API as SheetJS
const SHEETJS = 'https://cdn.jsdelivr.net/npm/xlsx-js-style@1.2.0/dist/xlsx.bundle.js';
export function loadSheetJS() {
  if (window.XLSX && window.XLSX.__styled) return Promise.resolve(window.XLSX);
  return new Promise((resolve, reject) => {
    const s = document.createElement('script'); s.src = SHEETJS; s.async = true;
    s.onload = () => { if (window.XLSX) window.XLSX.__styled = true; resolve(window.XLSX); }; s.onerror = () => reject(new Error('Could not load the spreadsheet writer. Check your internet connection.'));
    document.head.append(s);
  });
}

/**
 * sheets: [{ name, title?:[lines above the table], header:[...], rows:[[...]], total?:[...], widths?:[...], bands?:true }]
 * bands: body rows coloured light green, lighter green, none, repeating (payroll report).
 * Numbers stay numbers (formatted #,##0.00); text stays text (IDs and account numbers are never turned into numbers).
 */
export async function downloadXlsx(fileName, sheets) {
  const XLSX = await loadSheetJS();
  const wb = XLSX.utils.book_new();
  for (const sh of sheets) {
    const aoa = [...(sh.title || []).map((t) => [t]), ...(sh.title?.length ? [[]] : []), sh.header, ...sh.rows, ...(sh.total ? [sh.total] : [])];
    const ws = XLSX.utils.aoa_to_sheet(aoa);
    const range = XLSX.utils.decode_range(ws['!ref']);
    for (let r = (sh.title?.length ? sh.title.length + 2 : 1); r <= range.e.r; r++) for (let c = 0; c <= range.e.c; c++) {
      const cell = ws[XLSX.utils.encode_cell({ r, c })]; if (cell && cell.t === 'n') cell.z = '#,##0.00';
    }
    if (sh.bands) {
      const first = (sh.title?.length ? sh.title.length + 1 : 0);   // header row index
      const fill = (rgb) => ({ patternType: 'solid', fgColor: { rgb } });
      for (let c = 0; c <= range.e.c; c++) { const cell = ws[XLSX.utils.encode_cell({ r: first, c })]; if (cell) cell.s = { font: { bold: true, color: { rgb: '1D5F57' } }, fill: fill('EEF4F2'), alignment: { wrapText: true, vertical: 'bottom' } }; }
      sh.rows.forEach((_, i) => { const k = i % 3; if (k === 2) return;
        for (let c = 0; c <= range.e.c; c++) { const ref = XLSX.utils.encode_cell({ r: first + 1 + i, c }); if (!ws[ref]) ws[ref] = { t: 's', v: '' }; ws[ref].s = { fill: fill(k === 0 ? 'DCEFE7' : 'EEF8F3') }; } });
      if (sh.total) for (let c = 0; c <= range.e.c; c++) { const cell = ws[XLSX.utils.encode_cell({ r: first + 1 + sh.rows.length, c })]; if (cell) cell.s = { font: { bold: true }, border: { top: { style: 'thin', color: { rgb: '1D5F57' } } } }; }
    }
    ws['!cols'] = (sh.widths || sh.header.map((h) => Math.max(10, String(h).length + 2))).map((w) => ({ wch: w }));
    XLSX.utils.book_append_sheet(wb, ws, sh.name.slice(0, 31));
  }
  XLSX.writeFile(wb, fileName);
}
