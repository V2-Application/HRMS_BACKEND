using System.Data;
using System.Security.Claims;
using System.Text.Json;
using System.Text.RegularExpressions;
using ClosedXML.Excel;
using HRMSAPI.Extension;
using HRMSAPI.Services.NocReview;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;

namespace HRMSAPI.Controllers
{
    /// <summary>
    /// NOC Review (page /noc-review). HR uploads an Excel of separated employees with their NOC attachment
    /// link; each row is checked by Claude (signatures, stamp, ecode, name, department, designation) and
    /// then confirmed or corrected by HR. Tables: NocReviewBatch / NocReviewItem
    /// (DatabaseScripts/Create_NocReview_Tables_20261209.sql). Writes only to those two tables.
    /// </summary>
    [Route("api/[controller]")]
    [ApiController]
    [Authorize]
    [RequirePageAccess("/noc-review")]
    public class NocReviewController : ControllerBase
    {
        public static readonly string[] Statuses = { "Valid", "Incomplete", "Mismatch", "Dues Pending", "Wrong Document", "Unreadable" };
        private const int MaxRows = 5000;

        private readonly string _cs;
        private readonly NocReviewQueue _queue;
        private readonly NocReviewAi _ai;
        private readonly ILogger<NocReviewController> _log;

        public NocReviewController(IConfiguration config, NocReviewQueue queue, NocReviewAi ai, ILogger<NocReviewController> log)
        {
            _cs = config.GetConnectionString("DefaultConnection")!;
            _queue = queue;
            _ai = ai;
            _log = log;
        }

        private string CallerId() => User.FindFirst("EmployeeId")?.Value ?? User.FindFirst(ClaimTypes.NameIdentifier)?.Value ?? "?";

        private async Task<SqlConnection> OpenAsync(CancellationToken ct)
        {
            var con = new SqlConnection(_cs);
            await con.OpenAsync(ct);
            return con;
        }

        private static async Task<List<Dictionary<string, object?>>> ReadAllAsync(SqlCommand cmd, CancellationToken ct)
        {
            var list = new List<Dictionary<string, object?>>();
            await using var rd = await cmd.ExecuteReaderAsync(ct);
            while (await rd.ReadAsync(ct))
            {
                var d = new Dictionary<string, object?>(rd.FieldCount);
                for (int i = 0; i < rd.FieldCount; i++)
                {
                    var name = rd.GetName(i);
                    d[char.ToLowerInvariant(name[0]) + name[1..]] = rd.IsDBNull(i) ? null : rd.GetValue(i);
                }
                list.Add(d);
            }
            return list;
        }

        // ------------------------------------------------------------------ config / template

        [HttpGet("config")]
        public IActionResult GetConfig() => Ok(new { Status = true, AiConfigured = _ai.IsConfigured, Model = _ai.ModelId, Statuses });

        [HttpGet("template")]
        public IActionResult Template()
        {
            using var wb = new XLWorkbook();
            var ws = wb.Worksheets.Add("NOC Review");
            string[] h = { "Employee Code", "Employee Name", "Department", "Designation", "Store Code", "Location", "Date of Leaving", "Attachment Link" };
            for (int i = 0; i < h.Length; i++) ws.Cell(1, i + 1).Value = h[i];
            ws.Cell(2, 1).Value = "V12345"; ws.Cell(2, 2).Value = "RAM KUMAR"; ws.Cell(2, 3).Value = "RETAIL OPERATIONS";
            ws.Cell(2, 4).Value = "LOBM"; ws.Cell(2, 5).Value = "HB26"; ws.Cell(2, 6).Value = "AURNGBD"; ws.Cell(2, 7).Value = "25-Sep-2026";
            ws.Cell(2, 8).Value = "https://v2parivar.v2retail.com:9987/Uploads/InactiveAttachments/example_NOC_V12345.jpeg";
            ws.Row(1).Style.Font.Bold = true;
            ws.Columns().AdjustToContents();
            using var ms = new MemoryStream();
            wb.SaveAs(ms);
            return File(ms.ToArray(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "NOC_Review_Template.xlsx");
        }

        // ------------------------------------------------------------------ upload

        private static string Norm(string s) => Regex.Replace((s ?? "").ToLowerInvariant(), "[^a-z0-9]", "");

        private static readonly Dictionary<string, string[]> HeaderAliases = new()
        {
            ["ecode"] = new[] { "ecode", "empcode", "employeecode", "employeeecode", "code", "empid" },
            ["name"] = new[] { "employeename", "empname", "name", "fullname" },
            ["department"] = new[] { "department", "dept", "departmentname" },
            ["designation"] = new[] { "designation", "desg", "designationname" },
            ["store"] = new[] { "storecode", "stcode", "loccode", "locationcode", "store" },
            ["location"] = new[] { "location", "locname", "locationname", "storename" },
            ["dol"] = new[] { "dol", "dateofleaving", "dateofleft", "leavingdate", "separationdate", "dateofseparation" },
            ["link"] = new[] { "attachmentlink", "attachment", "attachmenturl", "noclink", "nocattachment", "noc", "link", "url", "document", "documentlink", "file" },
        };

        private static string? CellText(IXLCell c)
        {
            if (c.HasHyperlink && c.GetHyperlink().IsExternal) return c.GetHyperlink().ExternalAddress?.ToString();
            var s = c.GetFormattedString()?.Trim();
            return string.IsNullOrEmpty(s) ? null : s;
        }

        private static DateTime? CellDate(IXLCell c)
        {
            if (c.IsEmpty()) return null;
            if (c.DataType == XLDataType.DateTime) return c.GetDateTime().Date;
            if (c.DataType == XLDataType.Number) { try { return DateTime.FromOADate(c.GetDouble()).Date; } catch { return null; } }
            var s = c.GetString().Trim();
            string[] f = { "dd-MMM-yy", "dd-MMM-yyyy", "dd/MM/yyyy", "dd-MM-yyyy", "yyyy-MM-dd", "d-MMM-yy", "d/M/yyyy" };
            return DateTime.TryParseExact(s, f, System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None, out var d) ? d : null;
        }

        /// <summary>
        /// Upload the Excel. Columns are found by header name (Employee Code / Emp Code / Ecode, Employee Name,
        /// Department, Designation, Store Code, Location, DOL, Attachment Link ...). Missing name/department/
        /// designation/store are filled from the employee master. startAi=true queues every row for the AI check.
        /// </summary>
        [HttpPost("upload")]
        [RequestSizeLimit(50_000_000)]
        public async Task<IActionResult> Upload(IFormFile file, [FromQuery] bool startAi = true, CancellationToken ct = default)
        {
            if (file == null || file.Length == 0) return BadRequest(new { Status = false, Message = "No file uploaded." });
            if (!file.FileName.EndsWith(".xlsx", StringComparison.OrdinalIgnoreCase))
                return BadRequest(new { Status = false, Message = "Please upload an .xlsx file." });

            XLWorkbook wb;
            try { wb = new XLWorkbook(file.OpenReadStream()); }
            catch { return BadRequest(new { Status = false, Message = "The file could not be read as Excel (.xlsx)." }); }
            using var _wb = wb;
            var ws = wb.Worksheets.First();
            var headerRow = ws.FirstRowUsed();
            if (headerRow == null) return BadRequest(new { Status = false, Message = "The sheet is empty." });

            // map columns by header
            var headers = new Dictionary<int, string>();
            foreach (var c in headerRow.CellsUsed()) headers[c.Address.ColumnNumber] = c.GetString().Trim();
            var col = new Dictionary<string, int>();
            foreach (var (key, aliases) in HeaderAliases)
            {
                foreach (var a in aliases)
                {
                    var hit = headers.FirstOrDefault(h => Norm(h.Value) == a && !col.ContainsValue(h.Key));
                    if (hit.Key != 0) { col[key] = hit.Key; break; }
                }
            }
            if (!col.ContainsKey("link"))
            {
                var hit = headers.FirstOrDefault(h => Regex.IsMatch(Norm(h.Value), "link|attach|url") && !col.ContainsValue(h.Key));
                if (hit.Key != 0) col["link"] = hit.Key;
            }
            if (!col.ContainsKey("ecode")) return BadRequest(new { Status = false, Message = "No employee code column found (header like 'Employee Code', 'Emp Code' or 'Ecode')." });
            if (!col.ContainsKey("link")) return BadRequest(new { Status = false, Message = "No attachment link column found (header like 'Attachment Link' or 'NOC Link')." });

            var rows = new List<(int RowNo, string Ecode, string? Name, string? Dept, string? Desg, string? Store, string? Loc, DateTime? Dol, string? Link, string Json)>();
            var skipped = new List<string>();
            foreach (var r in ws.RowsUsed().Where(r => r.RowNumber() > headerRow.RowNumber()))
            {
                string? Get(string k) => col.TryGetValue(k, out var i) ? CellText(r.Cell(i)) : null;
                var ecode = Get("ecode")?.Trim().ToUpperInvariant();
                if (string.IsNullOrEmpty(ecode)) { if (!r.IsEmpty()) skipped.Add($"Row {r.RowNumber()}: no employee code"); continue; }
                var original = headers.ToDictionary(h => h.Value, h => CellText(r.Cell(h.Key)));
                rows.Add((r.RowNumber(), ecode, Get("name"), Get("department"), Get("designation"), Get("store"), Get("location"),
                          col.TryGetValue("dol", out var di) ? CellDate(r.Cell(di)) : null, Get("link"), JsonSerializer.Serialize(original)));
                if (rows.Count > MaxRows) return BadRequest(new { Status = false, Message = $"At most {MaxRows} rows per upload." });
            }
            if (rows.Count == 0) return BadRequest(new { Status = false, Message = "No rows with an employee code found." });

            await using var con = await OpenAsync(ct);

            // employee master lookup for missing details
            var master = new Dictionary<string, (string? Name, string? Dept, string? Desg, string? Store, string? Loc, DateTime? Dol)>(StringComparer.OrdinalIgnoreCase);
            var codes = rows.Select(r => r.Ecode).Distinct().ToList();
            for (int i = 0; i < codes.Count; i += 1000)
            {
                var chunk = codes.Skip(i).Take(1000).ToList();
                await using var cmd = new SqlCommand($@"
SELECT e.Ecode, e.[FULL NAME], dept.DepartmentName, desg.DesignationName, l.STCode, l.LocationName, TRY_CONVERT(date, e.DateOfLeft)
FROM dbo.tblEmployee e
LEFT JOIN dbo.tblDepartment dept ON dept.DepartmentId = e.DepartmentId
LEFT JOIN dbo.tblDesignation desg ON desg.DesignationId = e.DesignationId
LEFT JOIN dbo.tblLocation l ON l.LocationId = e.LocationId
WHERE e.Ecode IN ({string.Join(",", chunk.Select((_, k) => "@c" + k))})", con);
                for (int k = 0; k < chunk.Count; k++) cmd.Parameters.AddWithValue("@c" + k, chunk[k]);
                await using var rd = await cmd.ExecuteReaderAsync(ct);
                while (await rd.ReadAsync(ct))
                {
                    string? S(int x) => rd.IsDBNull(x) ? null : rd.GetValue(x)?.ToString()?.Trim();
                    master[rd.GetString(0)] = (S(1), S(2), S(3), S(4), S(5), rd.IsDBNull(6) ? null : rd.GetDateTime(6));
                }
            }

            int batchId;
            var notInMaster = 0;
            await using (var tx = (SqlTransaction)await con.BeginTransactionAsync(ct))
            {
                await using (var cmd = new SqlCommand(
                    "INSERT dbo.NocReviewBatch(FileName, TotalRows, UploadedBy) OUTPUT INSERTED.BatchId VALUES(@f, @n, @u)", con, tx))
                {
                    cmd.Parameters.AddWithValue("@f", Path.GetFileName(file.FileName));
                    cmd.Parameters.AddWithValue("@n", rows.Count);
                    cmd.Parameters.AddWithValue("@u", CallerId());
                    batchId = (int)(await cmd.ExecuteScalarAsync(ct))!;
                }

                var dt = new DataTable();
                foreach (var (n, t) in new (string, Type)[] { ("BatchId", typeof(int)), ("RowNo", typeof(int)), ("Ecode", typeof(string)), ("EmployeeName", typeof(string)),
                    ("Department", typeof(string)), ("Designation", typeof(string)), ("StoreCode", typeof(string)), ("Location", typeof(string)),
                    ("DateOfLeaving", typeof(DateTime)), ("AttachmentUrl", typeof(string)), ("SheetRowJson", typeof(string)), ("AiState", typeof(string)) })
                    dt.Columns.Add(n, t);
                string? Cut(string? s, int max) => s == null ? null : (s.Length > max ? s[..max] : s);
                foreach (var r in rows)
                {
                    master.TryGetValue(r.Ecode, out var m);
                    if (!master.ContainsKey(r.Ecode)) notInMaster++;
                    var state = startAi && _ai.IsConfigured && !string.IsNullOrWhiteSpace(r.Link) ? "Queued" : "Pending";
                    dt.Rows.Add(batchId, r.RowNo, Cut(r.Ecode, 50), Cut(r.Name ?? m.Name, 200), Cut(r.Dept ?? m.Dept, 200), Cut(r.Desg ?? m.Desg, 200),
                        Cut(r.Store ?? m.Store, 50), Cut(r.Loc ?? m.Loc, 200), (object?)(r.Dol ?? m.Dol) ?? DBNull.Value, Cut(r.Link?.Trim(), 1000), r.Json, state);
                }
                using var bulk = new SqlBulkCopy(con, SqlBulkCopyOptions.Default, tx) { DestinationTableName = "dbo.NocReviewItem" };
                foreach (DataColumn c in dt.Columns) bulk.ColumnMappings.Add(c.ColumnName, c.ColumnName);
                await bulk.WriteToServerAsync(dt, ct);
                await tx.CommitAsync(ct);
            }

            var queued = await EnqueueQueuedAsync(con, batchId, ct);
            _log.LogInformation("NocReview batch {Batch} uploaded by {User}: {Rows} rows, {Queued} queued", batchId, CallerId(), rows.Count, queued);
            return Ok(new
            {
                Status = true,
                BatchId = batchId,
                TotalRows = rows.Count,
                Queued = queued,
                NotInEmployeeMaster = notInMaster,
                NoLink = rows.Count(r => string.IsNullOrWhiteSpace(r.Link)),
                Skipped = skipped.Take(50),
                Message = !_ai.IsConfigured
                    ? $"{rows.Count} rows uploaded. AI review is not configured on this server, so rows wait for manual review."
                    : $"{rows.Count} rows uploaded; {queued} queued for AI review.",
            });
        }

        private async Task<int> EnqueueQueuedAsync(SqlConnection con, int batchId, CancellationToken ct)
        {
            await using var cmd = new SqlCommand("SELECT ItemId FROM dbo.NocReviewItem WHERE BatchId = @b AND AiState = 'Queued' ORDER BY ItemId", con);
            cmd.Parameters.AddWithValue("@b", batchId);
            var ids = new List<int>();
            await using (var rd = await cmd.ExecuteReaderAsync(ct))
                while (await rd.ReadAsync(ct)) ids.Add(rd.GetInt32(0));
            foreach (var id in ids) await _queue.EnqueueAsync(id);
            return ids.Count;
        }

        // ------------------------------------------------------------------ lists

        [HttpGet("batches")]
        public async Task<IActionResult> Batches(CancellationToken ct)
        {
            await using var con = await OpenAsync(ct);
            await using var cmd = new SqlCommand(@"
SELECT b.BatchId, b.FileName, b.TotalRows, b.UploadedBy, b.UploadedOn,
       ISNULL(u.[FULL NAME], '') AS UploadedByName,
       SUM(CASE WHEN i.AiState IN ('Queued') THEN 1 ELSE 0 END) AS Queued,
       SUM(CASE WHEN i.AiState = 'Done' THEN 1 ELSE 0 END) AS AiDone,
       SUM(CASE WHEN i.AiState = 'Error' THEN 1 ELSE 0 END) AS AiErrors,
       SUM(CASE WHEN i.FinalStatus IS NOT NULL THEN 1 ELSE 0 END) AS Confirmed,
       SUM(CASE WHEN ISNULL(i.FinalStatus, i.AiStatus) = 'Valid' THEN 1 ELSE 0 END) AS Valid
FROM dbo.NocReviewBatch b
LEFT JOIN dbo.NocReviewItem i ON i.BatchId = b.BatchId
LEFT JOIN dbo.tblEmployee u ON CAST(u.EmployeeId AS nvarchar(50)) = b.UploadedBy
WHERE b.IsDeleted = 0
GROUP BY b.BatchId, b.FileName, b.TotalRows, b.UploadedBy, b.UploadedOn, u.[FULL NAME]
ORDER BY b.BatchId DESC", con);
            return Ok(new { Status = true, Data = await ReadAllAsync(cmd, ct) });
        }

        private const string ItemColumns = @"
i.ItemId, i.BatchId, i.RowNo, i.Ecode, i.EmployeeName, i.Department, i.Designation, i.StoreCode, i.Location, i.DateOfLeaving, i.AttachmentUrl,
i.AiState, i.AiStatus, i.IsNocForm, i.EcodeMatch, i.NameMatch, i.DepartmentMatch, i.DesignationMatch, i.DolMatch,
i.StoreMgrSigned, i.AccountsSigned, i.LpSigned, i.LobmSigned, i.NoDuesAllRows, i.DuesPending, i.SignaturesPresent, i.SignatureCount,
i.StoreStampPresent, i.LpStampPresent, i.StampCount, i.StampPresent, i.HandoverFilled,
i.ExtractedEcode, i.ExtractedName, i.ExtractedDept, i.ExtractedDesg, i.ExtractedDoj, i.ExtractedResignDate, i.ExtractedLastWorking, i.ExtractedRelieving,
i.AiRemarks, i.AiError, i.AiReviewedOn,
i.FinalStatus, i.HrRemarks, i.ReviewedBy, i.ReviewedOn, ISNULL(i.FinalStatus, i.AiStatus) AS EffectiveStatus";

        /// <summary>Items of a batch. status = a review status, 'Unconfirmed', 'Error' or 'Pending'; search = ecode/name.</summary>
        [HttpGet("batches/{batchId:int}/items")]
        public async Task<IActionResult> Items(int batchId, [FromQuery] string? status, [FromQuery] string? search,
                                               [FromQuery] int page = 1, [FromQuery] int pageSize = 50, CancellationToken ct = default)
        {
            page = Math.Max(1, page);
            pageSize = Math.Clamp(pageSize, 1, 500);
            var where = "i.BatchId = @b";
            if (!string.IsNullOrWhiteSpace(status))
            {
                where += status switch
                {
                    "Unconfirmed" => " AND i.FinalStatus IS NULL AND i.AiState = 'Done'",
                    "Error" => " AND i.AiState = 'Error'",
                    "Pending" => " AND i.AiState IN ('Pending','Queued')",
                    _ => " AND ISNULL(i.FinalStatus, i.AiStatus) = @st",
                };
            }
            if (!string.IsNullOrWhiteSpace(search)) where += " AND (i.Ecode LIKE @q + '%' OR i.EmployeeName LIKE '%' + @q + '%')";

            await using var con = await OpenAsync(ct);
            await using var cmd = new SqlCommand($@"
SELECT COUNT(*) FROM dbo.NocReviewItem i WHERE {where};
SELECT {ItemColumns} FROM dbo.NocReviewItem i WHERE {where}
ORDER BY i.RowNo OFFSET (@p - 1) * @ps ROWS FETCH NEXT @ps ROWS ONLY;", con);
            cmd.Parameters.AddWithValue("@b", batchId);
            cmd.Parameters.AddWithValue("@st", status ?? "");
            cmd.Parameters.AddWithValue("@q", search?.Trim() ?? "");
            cmd.Parameters.AddWithValue("@p", page);
            cmd.Parameters.AddWithValue("@ps", pageSize);

            int total;
            var items = new List<Dictionary<string, object?>>();
            await using (var rd = await cmd.ExecuteReaderAsync(ct))
            {
                await rd.ReadAsync(ct);
                total = rd.GetInt32(0);
                await rd.NextResultAsync(ct);
                while (await rd.ReadAsync(ct))
                {
                    var d = new Dictionary<string, object?>(rd.FieldCount);
                    for (int x = 0; x < rd.FieldCount; x++)
                    {
                        var n = rd.GetName(x);
                        d[char.ToLowerInvariant(n[0]) + n[1..]] = rd.IsDBNull(x) ? null : rd.GetValue(x);
                    }
                    items.Add(d);
                }
            }

            await using var sc = new SqlCommand(@"
SELECT ISNULL(ISNULL(FinalStatus, AiStatus), CASE AiState WHEN 'Error' THEN 'AI Error' ELSE 'Not checked' END) AS S, COUNT(*) AS N
FROM dbo.NocReviewItem WHERE BatchId = @b GROUP BY ISNULL(ISNULL(FinalStatus, AiStatus), CASE AiState WHEN 'Error' THEN 'AI Error' ELSE 'Not checked' END)", con);
            sc.Parameters.AddWithValue("@b", batchId);
            var summary = await ReadAllAsync(sc, ct);
            return Ok(new { Status = true, TotalCount = total, Items = items, Summary = summary });
        }

        // ------------------------------------------------------------------ AI runs

        /// <summary>Queue rows for the AI check. scope = "pending" (never checked or failed, default) or "all".</summary>
        [HttpPost("batches/{batchId:int}/run")]
        public async Task<IActionResult> Run(int batchId, [FromQuery] string scope = "pending", CancellationToken ct = default)
        {
            if (!_ai.IsConfigured) return StatusCode(503, new { Status = false, Message = "AI review is not configured on this server (no Gemini API key)." });
            await using var con = await OpenAsync(ct);
            await using var cmd = new SqlCommand($@"
UPDATE dbo.NocReviewItem SET AiState = 'Queued', AiError = NULL
WHERE BatchId = @b AND ISNULL(AttachmentUrl,'') <> '' AND AiState <> 'Queued'
  {(scope == "all" ? "" : "AND AiState IN ('Pending','Error')")}", con);
            cmd.Parameters.AddWithValue("@b", batchId);
            await cmd.ExecuteNonQueryAsync(ct);
            var queued = await EnqueueQueuedAsync(con, batchId, ct);
            return Ok(new { Status = true, Queued = queued, Message = $"{queued} row(s) queued for AI review." });
        }

        [HttpPost("items/{itemId:int}/rerun")]
        public async Task<IActionResult> Rerun(int itemId, CancellationToken ct)
        {
            if (!_ai.IsConfigured) return StatusCode(503, new { Status = false, Message = "AI review is not configured on this server (no Gemini API key)." });
            await using var con = await OpenAsync(ct);
            await using var cmd = new SqlCommand(
                "UPDATE dbo.NocReviewItem SET AiState = 'Queued', AiError = NULL WHERE ItemId = @i AND ISNULL(AttachmentUrl,'') <> ''", con);
            cmd.Parameters.AddWithValue("@i", itemId);
            if (await cmd.ExecuteNonQueryAsync(ct) == 0) return BadRequest(new { Status = false, Message = "Row not found or it has no attachment link." });
            await _queue.EnqueueAsync(itemId);
            return Ok(new { Status = true, Message = "Queued for AI review." });
        }

        // ------------------------------------------------------------------ HR confirmation

        public class ConfirmRequest
        {
            public string? FinalStatus { get; set; }
            public string? HrRemarks { get; set; }
        }

        [HttpPut("items/{itemId:int}/confirm")]
        public async Task<IActionResult> Confirm(int itemId, [FromBody] ConfirmRequest req, CancellationToken ct)
        {
            if (req == null || !Statuses.Contains(req.FinalStatus))
                return BadRequest(new { Status = false, Message = "FinalStatus must be one of: " + string.Join(", ", Statuses) });
            var remarks = req.HrRemarks?.Trim();
            if (remarks?.Length > 1000) return BadRequest(new { Status = false, Message = "Remarks can be at most 1000 characters." });
            await using var con = await OpenAsync(ct);
            await using var cmd = new SqlCommand(@"
UPDATE dbo.NocReviewItem SET FinalStatus = @s, HrRemarks = @r, ReviewedBy = @u, ReviewedOn = SYSUTCDATETIME() WHERE ItemId = @i", con);
            cmd.Parameters.AddWithValue("@i", itemId);
            cmd.Parameters.AddWithValue("@s", req.FinalStatus);
            cmd.Parameters.AddWithValue("@r", (object?)remarks ?? DBNull.Value);
            cmd.Parameters.AddWithValue("@u", CallerId());
            if (await cmd.ExecuteNonQueryAsync(ct) == 0) return NotFound(new { Status = false, Message = "Row not found." });
            return Ok(new { Status = true, Message = "Saved." });
        }

        /// <summary>Accept the AI status as final for every AI-checked row HR has not confirmed yet (optionally one status only).</summary>
        [HttpPost("batches/{batchId:int}/accept-ai")]
        public async Task<IActionResult> AcceptAi(int batchId, [FromQuery] string? status, CancellationToken ct)
        {
            if (!string.IsNullOrEmpty(status) && !Statuses.Contains(status))
                return BadRequest(new { Status = false, Message = "Unknown status." });
            await using var con = await OpenAsync(ct);
            await using var cmd = new SqlCommand($@"
UPDATE dbo.NocReviewItem SET FinalStatus = AiStatus, ReviewedBy = @u, ReviewedOn = SYSUTCDATETIME()
WHERE BatchId = @b AND AiState = 'Done' AND FinalStatus IS NULL AND AiStatus IS NOT NULL {(string.IsNullOrEmpty(status) ? "" : "AND AiStatus = @s")}", con);
            cmd.Parameters.AddWithValue("@b", batchId);
            cmd.Parameters.AddWithValue("@u", CallerId());
            cmd.Parameters.AddWithValue("@s", status ?? "");
            var n = await cmd.ExecuteNonQueryAsync(ct);
            return Ok(new { Status = true, Updated = n, Message = $"{n} row(s) confirmed with the AI result." });
        }

        [HttpDelete("batches/{batchId:int}")]
        public async Task<IActionResult> DeleteBatch(int batchId, CancellationToken ct)
        {
            await using var con = await OpenAsync(ct);
            await using var cmd = new SqlCommand(@"
UPDATE dbo.NocReviewBatch SET IsDeleted = 1 WHERE BatchId = @b;
UPDATE dbo.NocReviewItem SET AiState = 'Pending' WHERE BatchId = @b AND AiState = 'Queued';", con);
            cmd.Parameters.AddWithValue("@b", batchId);
            await cmd.ExecuteNonQueryAsync(ct);
            return Ok(new { Status = true, Message = "Batch removed." });
        }

        // ------------------------------------------------------------------ attachment viewer

        /// <summary>Streams the row's attachment so the page can show it next to the checklist.</summary>
        [HttpGet("items/{itemId:int}/file")]
        public async Task<IActionResult> ItemFile(int itemId, CancellationToken ct)
        {
            string? url;
            await using (var con = await OpenAsync(ct))
            await using (var cmd = new SqlCommand("SELECT AttachmentUrl FROM dbo.NocReviewItem WHERE ItemId = @i", con))
            {
                cmd.Parameters.AddWithValue("@i", itemId);
                url = await cmd.ExecuteScalarAsync(ct) as string;
            }
            try
            {
                var (bytes, _, media) = await _ai.LoadAttachmentAsync(url ?? "", ct);
                return File(bytes, media);
            }
            catch (NocReviewException ex)
            {
                return BadRequest(new { Status = false, Message = ex.Message });
            }
        }

        // ------------------------------------------------------------------ report

        [HttpGet("batches/{batchId:int}/export")]
        public async Task<IActionResult> Export(int batchId, CancellationToken ct)
        {
            await using var con = await OpenAsync(ct);
            string fileName;
            await using (var bc = new SqlCommand("SELECT FileName FROM dbo.NocReviewBatch WHERE BatchId = @b", con))
            {
                bc.Parameters.AddWithValue("@b", batchId);
                fileName = await bc.ExecuteScalarAsync(ct) as string ?? $"batch{batchId}";
            }
            await using var cmd = new SqlCommand($@"
SELECT {ItemColumns}, ISNULL(r.[FULL NAME], '') AS ReviewedByName
FROM dbo.NocReviewItem i
LEFT JOIN dbo.tblEmployee r ON CAST(r.EmployeeId AS nvarchar(50)) = i.ReviewedBy
WHERE i.BatchId = @b ORDER BY i.RowNo", con);
            cmd.Parameters.AddWithValue("@b", batchId);
            var rows = await ReadAllAsync(cmd, ct);

            string Yn(object? v) => v is bool b ? (b ? "Yes" : "No") : "";
            string Word(object? v) => v?.ToString() switch
            {
                "match" => "Match", "mismatch" => "Mismatch", "not_found" => "Not on form",
                "yes" => "Yes", "partial" => "Partial", "no" => "No", "not_applicable" => "N/A", var s => s ?? "",
            };
            var cols = new (string Header, Func<Dictionary<string, object?>, object?> Get)[]
            {
                ("Row #", r => r["rowNo"]), ("Employee Code", r => r["ecode"]), ("Employee Name", r => r["employeeName"]),
                ("Department", r => r["department"]), ("Designation", r => r["designation"]), ("Store Code", r => r["storeCode"]),
                ("Location", r => r["location"]), ("Date of Leaving", r => r["dateOfLeaving"] is DateTime d ? d.ToString("dd-MMM-yy") : ""),
                ("Final Status", r => r["effectiveStatus"] ?? (r["aiState"]?.ToString() == "Error" ? "AI Error" : "Not checked")),
                ("Confirmed by HR", r => r["finalStatus"] != null ? "Yes" : "No"),
                ("AI Status", r => r["aiStatus"]), ("NOC Form", r => Yn(r["isNocForm"])),
                ("Ecode on Form", r => Word(r["ecodeMatch"])), ("Name on Form", r => Word(r["nameMatch"])),
                ("Department on Form", r => Word(r["departmentMatch"])), ("Designation on Form", r => Word(r["designationMatch"])),
                ("DOL on Form", r => Word(r["dolMatch"])),
                ("Store Mgr Signed", r => Yn(r["storeMgrSigned"])), ("Accounts Signed", r => Yn(r["accountsSigned"])),
                ("LP Signed", r => Yn(r["lpSigned"])), ("LOBM Signed", r => Yn(r["lobmSigned"])),
                ("No Dues (all rows)", r => Word(r["noDuesAllRows"])), ("Dues Pending", r => Yn(r["duesPending"])),
                ("Signature Count", r => r["signatureCount"]),
                ("Store Stamp", r => Yn(r["storeStampPresent"])), ("LP Stamp", r => Yn(r["lpStampPresent"])), ("Stamp Count", r => r["stampCount"]),
                ("Handover Filled", r => Word(r["handoverFilled"])),
                ("Ecode Written", r => r["extractedEcode"]), ("Name Written", r => r["extractedName"]),
                ("Department Written", r => r["extractedDept"]), ("Designation Written", r => r["extractedDesg"]),
                ("DOJ Written", r => r["extractedDoj"]), ("Resignation Date Written", r => r["extractedResignDate"]),
                ("Last Working Date Written", r => r["extractedLastWorking"]), ("Relieving Date Written", r => r["extractedRelieving"]),
                ("AI Remarks", r => r["aiRemarks"] ?? r["aiError"]), ("HR Remarks", r => r["hrRemarks"]),
                ("Reviewed By", r => r["reviewedByName"]), ("Reviewed On", r => r["reviewedOn"] is DateTime d ? d.AddMinutes(330).ToString("dd-MMM-yy HH:mm") : ""),
                ("Attachment Link", r => r["attachmentUrl"]),
            };

            using var wb = new XLWorkbook();
            var ws = wb.Worksheets.Add("NOC Review");
            for (int c = 0; c < cols.Length; c++) ws.Cell(1, c + 1).Value = cols[c].Header;
            int rowIdx = 1;
            foreach (var r in rows)
            {
                rowIdx++;
                for (int c = 0; c < cols.Length; c++)
                {
                    var v = cols[c].Get(r);
                    var cell = ws.Cell(rowIdx, c + 1);
                    if (v is int i) cell.Value = i; else cell.Value = v?.ToString() ?? "";
                }
                var st = ws.Cell(rowIdx, 9);
                st.Style.Fill.BackgroundColor = st.GetString() switch
                {
                    "Valid" => XLColor.FromHtml("#d9f2e3"), "Incomplete" => XLColor.FromHtml("#fff1c2"),
                    "Mismatch" or "Wrong Document" or "Dues Pending" => XLColor.FromHtml("#f9d6d5"), _ => XLColor.FromHtml("#eeeeee"),
                };
            }
            ws.Row(1).Style.Font.Bold = true;
            ws.SheetView.FreezeRows(1);
            ws.RangeUsed()?.SetAutoFilter();
            ws.Columns().AdjustToContents(1, Math.Min(rowIdx, 300));
            for (int c = 1; c <= cols.Length; c++) ws.Column(c).Width = Math.Min(ws.Column(c).Width, 60);

            var sum = wb.Worksheets.Add("Summary");
            sum.Cell(1, 1).Value = $"NOC Review - {fileName}";
            sum.Cell(1, 1).Style.Font.Bold = true;
            sum.Cell(3, 1).Value = "Final Status"; sum.Cell(3, 2).Value = "Count"; sum.Range(3, 1, 3, 2).Style.Font.Bold = true;
            int s = 3;
            foreach (var g in rows.GroupBy(r => r["effectiveStatus"]?.ToString() ?? (r["aiState"]?.ToString() == "Error" ? "AI Error" : "Not checked"))
                                  .OrderBy(g => Array.IndexOf(Statuses, g.Key) is var k && k < 0 ? 99 : k))
            {
                s++;
                sum.Cell(s, 1).Value = g.Key;
                sum.Cell(s, 2).Value = g.Count();
            }
            s++;
            sum.Cell(s, 1).Value = "Total"; sum.Cell(s, 2).Value = rows.Count; sum.Range(s, 1, s, 2).Style.Font.Bold = true;
            sum.Cell(s + 2, 1).Value = "Confirmed by HR"; sum.Cell(s + 2, 2).Value = rows.Count(r => r["finalStatus"] != null);
            sum.Cell(s + 3, 1).Value = "Valid = V2 NO DUES / CLEARANCE FORM of this employee: ecode, name, department and designation written and matching, 'No Dues' in every row, Store Manager and LP signed, at least one stamp.";
            sum.Columns(1, 2).AdjustToContents();

            using var ms = new MemoryStream();
            wb.SaveAs(ms);
            var outName = $"NOC_Review_{Path.GetFileNameWithoutExtension(fileName)}_{DateTime.Now:yyyyMMdd_HHmm}.xlsx";
            return File(ms.ToArray(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", outName);
        }
    }
}
