using DocumentFormat.OpenXml;
using DocumentFormat.OpenXml.Packaging;
using DocumentFormat.OpenXml.Spreadsheet;
using System;
using System.Data.Common;
using System.IO;
using System.Text;
using System.Threading.Tasks;

namespace HRMSAPI.Extension
{
    /// <summary>
    /// Writes a DbDataReader straight into a single-sheet .xlsx with OpenXmlWriter (SAX style), so
    /// memory stays flat even for a few hundred thousand rows. Header row is bold; dates use
    /// dd-mmm-yy (dd-mmm-yy hh:mm when there is a time part); TIME values are written as hh:mm:ss text.
    /// </summary>
    public static class StreamingXlsx
    {
        private const int MaxExcelRows = 1_048_576;

        // CellFormat indexes in the stylesheet below
        private const uint StyleDate = 1, StyleDateTime = 2, StyleHeader = 3;

        /// <summary>
        /// Columns computed in HRMS and inserted into the proc's output (the proc itself is untouched).
        /// Inserted right after the column named <see cref="InsertAfter"/> (appended at the end if that
        /// column is missing). <see cref="Values"/> gets the current reader row and returns one value per
        /// header (null array / null or empty value = blank cells).
        /// </summary>
        public sealed record ExtraColumn(string[] Headers, string InsertAfter, Func<DbDataReader, string?[]?> Values);

        public static async Task WriteAsync(Stream output, string sheetName, DbDataReader reader, ExtraColumn? extra = null)
        {
            using var doc = SpreadsheetDocument.Create(output, SpreadsheetDocumentType.Workbook);
            var wbPart = doc.AddWorkbookPart();
            wbPart.AddNewPart<WorkbookStylesPart>().Stylesheet = BuildStylesheet();
            var wsPart = wbPart.AddNewPart<WorksheetPart>();

            int colCount = reader.FieldCount;
            // extra column goes after source column index `extraAfter` (-1 = none, colCount-1 = at the end)
            int extraAfter = -1;
            if (extra != null)
            {
                extraAfter = colCount - 1;
                for (int c = 0; c < colCount; c++)
                    if (string.Equals(reader.GetName(c), extra.InsertAfter, StringComparison.OrdinalIgnoreCase)) { extraAfter = c; break; }
            }

            using (var w = OpenXmlWriter.Create(wsPart))
            {
                w.WriteStartElement(new Worksheet());
                w.WriteStartElement(new SheetData());

                w.WriteStartElement(new Row());
                for (int c = 0; c < colCount; c++)
                {
                    w.WriteElement(TextCell(reader.GetName(c), StyleHeader));
                    if (c == extraAfter)
                        foreach (var h in extra!.Headers) w.WriteElement(TextCell(h, StyleHeader));
                }
                w.WriteEndElement();

                int rows = 1;
                while (await reader.ReadAsync())
                {
                    if (++rows > MaxExcelRows)
                        throw new InvalidOperationException("Report has more rows than an Excel sheet can hold.");
                    w.WriteStartElement(new Row());
                    for (int c = 0; c < colCount; c++)
                    {
                        w.WriteElement(reader.IsDBNull(c) ? new Cell() : ToCell(reader.GetValue(c)));
                        if (c == extraAfter)
                        {
                            var vals = extra!.Values(reader);
                            for (int k = 0; k < extra.Headers.Length; k++)
                            {
                                var v = vals != null && k < vals.Length ? vals[k] : null;
                                w.WriteElement(string.IsNullOrEmpty(v) ? new Cell() : TextCell(v));
                            }
                        }
                    }
                    w.WriteEndElement();
                }

                w.WriteEndElement(); // SheetData
                w.WriteEndElement(); // Worksheet
            }

            wbPart.Workbook = new Workbook(new Sheets(new Sheet
            {
                Id = wbPart.GetIdOfPart(wsPart),
                SheetId = 1,
                Name = string.IsNullOrWhiteSpace(sheetName) ? "Sheet1" : sheetName,
            }));
            wbPart.Workbook.Save();
        }

        private static Cell ToCell(object v)
        {
            switch (v)
            {
                case DateTime dt:
                    return new Cell
                    {
                        CellValue = new CellValue(dt.ToOADate().ToString(System.Globalization.CultureInfo.InvariantCulture)),
                        StyleIndex = dt.TimeOfDay == TimeSpan.Zero ? StyleDate : StyleDateTime,
                    };
                case DateTimeOffset dto:
                    return ToCell(dto.DateTime);
                case TimeSpan ts:
                    return TextCell(ts.ToString(@"hh\:mm\:ss"));
                case bool b:
                    return new Cell { DataType = CellValues.Boolean, CellValue = new CellValue(b ? "1" : "0") };
                case byte or short or int or long or decimal or double or float:
                    return new Cell
                    {
                        DataType = CellValues.Number,
                        CellValue = new CellValue(Convert.ToString(v, System.Globalization.CultureInfo.InvariantCulture) ?? "0"),
                    };
                default:
                    return TextCell(Convert.ToString(v, System.Globalization.CultureInfo.InvariantCulture) ?? string.Empty);
            }
        }

        private static Cell TextCell(string s, uint style = 0)
        {
            var cell = new Cell
            {
                DataType = CellValues.InlineString,
                InlineString = new InlineString(new Text(Clean(s)) { Space = SpaceProcessingModeValues.Preserve }),
            };
            if (style != 0) cell.StyleIndex = style;
            return cell;
        }

        // Strip characters that are illegal in XML (control chars from punch-machine data etc.)
        private static string Clean(string s)
        {
            if (string.IsNullOrEmpty(s)) return string.Empty;
            StringBuilder? sb = null;
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                bool ok = ch == '\t' || ch == '\n' || ch == '\r' || (ch >= 0x20 && ch <= 0xD7FF) || (ch >= 0xE000 && ch <= 0xFFFD)
                          || (char.IsHighSurrogate(ch) && i + 1 < s.Length && char.IsLowSurrogate(s[i + 1]))
                          || (char.IsLowSurrogate(ch) && i > 0 && char.IsHighSurrogate(s[i - 1]));
                if (!ok) { sb ??= new StringBuilder(s, 0, i, s.Length); continue; }
                sb?.Append(ch);
            }
            return sb?.ToString() ?? s;
        }

        private static Stylesheet BuildStylesheet() => new Stylesheet(
            new NumberingFormats(
                new NumberingFormat { NumberFormatId = 164, FormatCode = "dd-mmm-yy" },
                new NumberingFormat { NumberFormatId = 165, FormatCode = "dd-mmm-yy hh:mm" })
            { Count = 2 },
            new Fonts(new Font(), new Font(new Bold())) { Count = 2 },
            new Fills(
                new Fill(new PatternFill { PatternType = PatternValues.None }),
                new Fill(new PatternFill { PatternType = PatternValues.Gray125 }))
            { Count = 2 },
            new Borders(new Border()) { Count = 1 },
            new CellStyleFormats(new CellFormat()) { Count = 1 },
            new CellFormats(
                new CellFormat(),
                new CellFormat { NumberFormatId = 164, ApplyNumberFormat = true },
                new CellFormat { NumberFormatId = 165, ApplyNumberFormat = true },
                new CellFormat { FontId = 1, ApplyFont = true })
            { Count = 4 },
            new CellStyles(new CellStyle { Name = "Normal", FormatId = 0, BuiltinId = 0 }) { Count = 1 });
    }
}
