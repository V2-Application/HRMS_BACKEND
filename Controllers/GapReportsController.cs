using ClosedXML.Excel;
using HRMSAPI.Extension;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using System;
using System.Collections.Generic;
using System.Data;
using System.IO;
using System.Threading.Tasks;

namespace HRMSAPI.Controllers
{
    /// <summary>
    /// Gap Reports - exports the absconding gap reports (read-only) as Excel.
    /// Each report is backed by a stored procedure; the proc only SELECTs (marks/changes nothing).
    /// </summary>
    [ApiController]
    [Route("api/[controller]")]
    [Authorize]
    public class GapReportsController : ControllerBase
    {
        private readonly IConfiguration _config;
        public GapReportsController(IConfiguration config) { _config = config; }

        // report key -> (stored proc, file prefix, whether the proc takes @BatchSize)
        private static readonly Dictionary<string, (string Proc, string FilePrefix, bool HasBatch)> Reports =
            new(StringComparer.OrdinalIgnoreCase)
            {
                ["location"] = ("dbo.usp_LocationWiseAbscondingReport", "LOC_Absconding_Report_", true),
                ["employee"] = ("dbo.usp_EmployeeWiseAbscondingReport", "EMP_Absconding_Report_", false),
                ["mispunch"] = ("dbo.usp_MispunchGapReport", "MISPUNCH_Gap_Report_", false),
                ["mispunch-loc"] = ("dbo.usp_LocationWiseMispunchReport", "LOC_Mispunch_Gap_Report_", false),
                ["geofence-loc"] = ("dbo.usp_LocationWiseGeofenceReport", "LOC_Geofence_Gap_Report_", false),
                ["geofence-emp"] = ("dbo.usp_EmployeeWiseGeofenceReport", "EMP_Geofence_Gap_Report_", false),
                ["regularization-loc"] = ("dbo.usp_LocationWiseRegularizationReport", "LOC_Regularization_Gap_Report_", false),
                ["regularization-emp"] = ("dbo.usp_EmployeeWiseRegularizationReport", "EMP_Regularization_Gap_Report_", false),
                ["lastpunch-sep"] = ("dbo.usp_LastPunchVsSeparationGapReport", "LastPunch_vs_Separation_HighAgeing_Gap_Report_", false),
                ["lastpunch-after-sep"] = ("dbo.usp_LastPunchAfterSeparationGapReport", "LastPunch_After_Separation_Gap_Report_", false),
                ["sep-fnf-pending"] = ("dbo.usp_SeparatedFnFPendingGapReport", "Separated_But_FnF_Pending_Gap_Report_", false),
                ["sep-lastpunch-missing"] = ("dbo.usp_SeparatedLastPunchMissingGapReport", "Separated_But_LastPunch_Missing_Gap_Report_", false),
                ["sep-resignation-missing"] = ("dbo.usp_SeparatedResignationMissingGapReport", "Separated_But_Resignation_Missing_Gap_Report_", false),
                ["rm-geofence-pending"] = ("dbo.usp_RMGeofenceApprovalPendingGapReport", "LOC_RM_Geofence_Approval_Pending_Gap_Report_", false),
                ["rm-regularization-pending"] = ("dbo.usp_RMRegularizationApprovalPendingGapReport", "LOC_RM_Regularization_Approval_Pending_Gap_Report_", false),
                ["audit-regularization-pending"] = ("dbo.usp_AuditRegularizationApprovalPendingGapReport", "LOC_Audit_Regularization_Approval_Pending_Gap_Report_", false),
                ["absent-loc"] = ("dbo.usp_LocationWiseAbsentReport", "LOC_Absent_TD_MTD_Gap_Report_", false),
                ["actemp-vs-attend-loc"] = ("dbo.usp_LocationWiseActEmpVsAttendanceReport", "LOC_ActEmp_vs_ActAttend_Gap_Report_", false),
                ["bgtemp-vs-attend-loc"] = ("dbo.usp_LocationWiseBgtEmpVsAttendanceReport", "LOC_BgtEmp_vs_ActEmp_Gap_Report_", false),
                ["bgtemp-vs-actattend-loc"] = ("dbo.usp_LocationWiseBgtEmpVsActAttendanceReport", "LOC_BgtEmp_vs_ActAttend_Gap_Report_", false),
                ["deptbgt-vs-actemp-loc"] = ("dbo.usp_LocationDeptWiseBgtEmpVsActEmpReport", "LOC_Dept_BgtEmp_vs_ActEmp_Gap_Report_", false),
                ["absent-emp"] = ("dbo.usp_EmployeeWiseAbsentReport", "LOC_EMP_Absent_TD_MTD_Gap_Report_", false),
                ["subdeptbgt-vs-actemp-loc"] = ("dbo.usp_LocationSubDeptWiseBgtEmpVsActEmpReport", "LOC_SubDept_BgtEmp_vs_ActEmp_Gap_Report_", false),
                ["manual-gf-present-gt4"] = ("dbo.usp_LocEmpManualGFPresentGapReport", "LOC_EMP_Manual_GF_Present_GT4_Gap_Report_", false),
                ["leave-availed-gt4"] = ("dbo.usp_LocEmpLeaveAvailedGapReport", "LOC_EMP_Leave_Availed_GT4_Gap_Report_", false),
                ["lm-vs-tm-gross-gap"] = ("dbo.usp_LocEmpLMvsTMGrossGapReport", "LOC_EMP_LM_vs_TM_Gross_Salary_Gap_Report_", false),
                ["emp-loc-change-lm-vs-tm"] = ("dbo.usp_EmpLocChangeLMvsTMGapReport", "EMP_LOC_Change_LM_vs_TM_Gap_Report_", false),
            };

        /// <summary>Dropdown options for the Gap Reports page.</summary>
        [HttpGet("List")]
        public IActionResult List()
        {
            var list = new[]
            {
                new { key = "location", name = "Location-wise Absconding Report", category = "Absconding" },
                new { key = "employee", name = "Employee-wise Absconding Report", category = "Absconding" },
                new { key = "mispunch", name = "TD/MTD Mis-Punch Gap Report (Employee-wise)", category = "Attendance" },
                new { key = "mispunch-loc", name = "TD/MTD Mis-Punch Gap Report (Location-wise)", category = "Attendance" },
                new { key = "geofence-loc", name = "TD/MTD Geo-Fencing Gap Report (Location-wise)", category = "Attendance" },
                new { key = "geofence-emp", name = "TD/MTD Geo-Fencing Gap Report (Employee-wise)", category = "Attendance" },
                new { key = "regularization-loc", name = "TD/MTD Regularization Gap Report (Location-wise)", category = "Attendance" },
                new { key = "regularization-emp", name = "TD/MTD Regularization Gap Report (Employee-wise)", category = "Attendance" },
                new { key = "lastpunch-sep", name = "Last Punch vs Separation High Ageing Gap Report", category = "Separation" },
                new { key = "lastpunch-after-sep", name = "Last Punching Shows After Separation Gap Report", category = "Separation" },
                new { key = "sep-fnf-pending", name = "Separated But F&F Pending Gap Report", category = "Separation" },
                new { key = "sep-lastpunch-missing", name = "Separated But Last Punch Date Missing Gap Report", category = "Separation" },
                new { key = "sep-resignation-missing", name = "Separated But Resignation Missing Gap Report", category = "Separation" },
                new { key = "rm-geofence-pending", name = "TD/MTD RM Geo-Fencing Approval Pending Gap Report", category = "Approval Pending" },
                new { key = "rm-regularization-pending", name = "TD/MTD RM Regularization Approval Pending Gap Report", category = "Approval Pending" },
                new { key = "audit-regularization-pending", name = "TD/MTD Audit Regularization Approval Pending Gap Report", category = "Approval Pending" },
                new { key = "absent-loc", name = "Location-wise Absent TD/MTD Gap Report", category = "Attendance" },
                new { key = "actemp-vs-attend-loc", name = "Location-wise Act Emp vs Act Attendance Gap Report", category = "Manpower / Budget" },
                new { key = "bgtemp-vs-attend-loc", name = "Location-wise Bgt Emp vs Act Emp Gap Report", category = "Manpower / Budget" },
                new { key = "bgtemp-vs-actattend-loc", name = "Location-wise Bgt Emp vs Act Attendance Gap Report", category = "Manpower / Budget" },
                new { key = "deptbgt-vs-actemp-loc", name = "Location-Dept-wise Bgt Emp vs Act Emp Gap Report", category = "Manpower / Budget" },
                new { key = "absent-emp", name = "Employee-wise Absent TD/MTD Gap Report", category = "Attendance" },
                new { key = "subdeptbgt-vs-actemp-loc", name = "Location-SubDept-wise Bgt Emp vs Act Emp Gap Report", category = "Manpower / Budget" },
                new { key = "manual-gf-present-gt4", name = "Location-Employee Manual & GF Present > 4 Days Gap Report", category = "Manual / GF & Leave" },
                new { key = "leave-availed-gt4", name = "Location-Employee Leave Availed > 4 Days Gap Report", category = "Manual / GF & Leave" },
                new { key = "lm-vs-tm-gross-gap", name = "Location-Employee LM vs TM Gross Salary Gap Report", category = "LM vs TM (Salary/Loc)" },
                new { key = "emp-loc-change-lm-vs-tm", name = "Employee Location Change LM vs TM Gap Report", category = "LM vs TM (Salary/Loc)" },
                new { key = "dv2-attendance-summary", name = "Attendance Summary Report (Location-wise)", category = DataV2Category },
                new { key = "dv2-month-wise", name = "Month-wise Attendance Report (Employee-wise)", category = DataV2Category },
                new { key = "dv2-day-wise", name = "Day-wise Attendance Summary", category = DataV2Category },
                new { key = "dv2-punches-range", name = "Attendance Punches Range Report", category = DataV2Category },
            };
            return Ok(list);
        }

        // ------------------------------------------------------------------------------------------
        // Daily attendance reports that live in DataV2 (192.168.151.28 default instance).
        // HRMS does NOT keep a copy: it EXECs the DataV2 procs as they are through the linked server
        // [192.168.151.28] (RPC Out enabled), so any change made to a proc in DataV2 shows up here
        // automatically. The procs take no parameters - they always cover the 26th..yesterday cycle.
        // ------------------------------------------------------------------------------------------
        private const string DataV2Category = "Daily Attendance (DataV2)";
        private const string DataV2LinkedServer = "[192.168.151.28].DataV2.dbo.";

        // report key -> (DataV2 proc name, sheet name, file prefix)
        private static readonly Dictionary<string, (string Proc, string Sheet, string FilePrefix)> DataV2Reports =
            new(StringComparer.OrdinalIgnoreCase)
            {
                ["dv2-attendance-summary"] = ("USP_ATTENDANCE_SUMMARY_RPT", "ATTENDANCE_SUMMARY", "Attendance_Summary_Report_"),
                ["dv2-month-wise"] = ("USP_MONTH_WISE_ATTENDANCE_RPT", "MONTH_WISE", "Month_Wise_Attendance_Report_"),
                ["dv2-day-wise"] = ("USP_DAY_WISE_ATTENDANCE_SUMMARY", "DAY_WISE", "Day_Wise_Attendance_Summary_"),
                ["dv2-punches-range"] = ("USP_ATTENDANCE_PUNCHES_RANGE", "PUNCHES_RANGE", "Attendance_Punches_Range_"),
            };

        /// <summary>
        /// Runs one of the DataV2 daily attendance procs (unchanged, via the linked server) and returns
        /// it as .xlsx. The big ones are ~255k rows x 54-71 cols, so the sheet is written with a
        /// streaming OpenXmlWriter into a temp file instead of building a ClosedXML workbook in memory.
        /// Page-gated on /gap-reports (HR/admin roles only) because it carries every employee's punches.
        /// </summary>
        [HttpGet("ExportDataV2"), HRMSAPI.Extension.RequirePageAccess("/gap-reports")]
        public async Task<IActionResult> ExportDataV2([FromQuery] string report)
        {
            if (string.IsNullOrWhiteSpace(report) || !DataV2Reports.TryGetValue(report, out var def))
                return BadRequest("Unknown report.");

            var tempPath = Path.Combine(Path.GetTempPath(), $"hrms_dv2_{Guid.NewGuid():N}.xlsx");
            try
            {
                using (var conn = new SqlConnection(_config.GetConnectionString("DefaultConnection")))
                {
                    await conn.OpenAsync();

                    // Day-wise: add TEMPORARY LOCATION (Employee Movement temporary transfers) in HRMS,
                    // without touching the DataV2 proc.
                    StreamingXlsx.ExtraColumn? extra = null;
                    if (report.Equals("dv2-day-wise", StringComparison.OrdinalIgnoreCase))
                        extra = await TemporaryLocationColumnAsync(conn);

                    // def.Proc comes only from the fixed dictionary above (never from the request).
                    using var cmd = new SqlCommand("EXEC " + DataV2LinkedServer + def.Proc, conn)
                    {
                        CommandType = CommandType.Text,
                        CommandTimeout = 1200,
                    };
                    using var reader = await cmd.ExecuteReaderAsync();
                    while (reader.FieldCount == 0 && await reader.NextResultAsync()) { }
                    if (reader.FieldCount == 0)
                        return BadRequest("The DataV2 report returned no data.");

                    using var fs = new FileStream(tempPath, FileMode.Create, FileAccess.ReadWrite);
                    await StreamingXlsx.WriteAsync(fs, def.Sheet, reader, extra);
                }

                var stamp = DateTime.Today.AddDays(-1).ToString("yyyy-MM-dd");   // procs run up to yesterday
                var stream = new FileStream(tempPath, FileMode.Open, FileAccess.Read, FileShare.Read, 81920, FileOptions.DeleteOnClose);
                return File(stream, "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", $"{def.FilePrefix}{stamp}.xlsx");
            }
            catch (Exception ex)
            {
                try { if (System.IO.File.Exists(tempPath)) System.IO.File.Delete(tempPath); } catch { }
                return BadRequest("DataV2 report failed: " + ex.Message);
            }
        }

        /// <summary>
        /// TEMP LOC CODE + TEMP LOCATION NAME columns for the Day-wise report: for each row (EMP CODE + AttendanceDate),
        /// the store the employee was temporarily posted to through the Employee Movement module
        /// (approved TEMPORARY location transfer -> its AssignLocationHistory posting, active, not deleted,
        /// AssignedOnDate..ReleasedOnDate covering that day): store code + store name; blank if none.
        /// Placed right after [STATS-OLD/NEW].
        /// </summary>
        private static async Task<StreamingXlsx.ExtraColumn> TemporaryLocationColumnAsync(SqlConnection conn)
        {
            // same window as the DataV2 procs: 26th of the cycle .. yesterday
            var to = DateTime.Today.AddDays(-1);
            var from = to.Day >= 26 ? new DateTime(to.Year, to.Month, 26) : new DateTime(to.Year, to.Month, 26).AddMonths(-1);

            var postings = new Dictionary<string, List<(DateTime From, DateTime To, string Code, string Name)>>(StringComparer.OrdinalIgnoreCase);
            using (var cmd = new SqlCommand(@"
SELECT e.ECode, CAST(a.AssignedOnDate AS date) AS FromDt, CAST(a.ReleasedOnDate AS date) AS ToDt,
       ISNULL(l.STCode, '') AS STCode, ISNULL(l.LocationName, '') AS LocationName
FROM dbo.tblEmployeeMovementRequest r
JOIN dbo.AssignLocationHistory a ON a.AssignLocationHistoryId = r.AssignLocationHistoryId
JOIN dbo.tblEmployee e           ON e.EmployeeId = r.EmployeeId
LEFT JOIN dbo.tblLocation l      ON l.LocationId = a.AssignedLocation
WHERE r.LocationTransferType = 'TEMPORARY'
  AND a.IsActive = 1 AND ISNULL(a.IsDeleted, 0) = 0
  AND a.AssignedOnDate <= @To AND a.ReleasedOnDate >= @From", conn))
            {
                cmd.Parameters.Add(new SqlParameter("@From", SqlDbType.Date) { Value = from });
                cmd.Parameters.Add(new SqlParameter("@To", SqlDbType.DateTime) { Value = to.AddDays(1).AddSeconds(-1) });
                using var rd = await cmd.ExecuteReaderAsync();
                while (await rd.ReadAsync())
                {
                    if (rd.IsDBNull(0) || rd.IsDBNull(1) || rd.IsDBNull(2)) continue;
                    var ecode = rd.GetString(0).Trim();
                    if (!postings.TryGetValue(ecode, out var list)) postings[ecode] = list = new();
                    list.Add((rd.GetDateTime(1), rd.GetDateTime(2), rd.GetString(3).Trim(), rd.GetString(4).Trim()));
                }
            }

            int ecodeCol = -1, dateCol = -1;
            return new StreamingXlsx.ExtraColumn(new[] { "TEMP LOC CODE", "TEMP LOCATION NAME" }, "STATS-OLD/NEW", r =>
            {
                if (postings.Count == 0) return null;
                if (ecodeCol < 0)
                {
                    ecodeCol = r.GetOrdinal("EMP CODE");
                    dateCol = r.GetOrdinal("AttendanceDate");
                }
                if (r.IsDBNull(ecodeCol) || r.IsDBNull(dateCol)) return null;
                var ecode = Convert.ToString(r.GetValue(ecodeCol))?.Trim();
                if (string.IsNullOrEmpty(ecode) || !postings.TryGetValue(ecode, out var list)) return null;
                var day = Convert.ToDateTime(r.GetValue(dateCol)).Date;
                foreach (var p in list)
                    if (day >= p.From && day <= p.To) return new string?[] { p.Code, p.Name };
                return null;
            });
        }

        /// <summary>Runs the selected report's stored proc and streams it back as an .xlsx file.</summary>
        [HttpGet("Export")]
        public async Task<IActionResult> Export([FromQuery] string report, [FromQuery] DateTime? asOfDate = null)
        {
            if (string.IsNullOrWhiteSpace(report) || !Reports.TryGetValue(report, out var def))
                return BadRequest("Unknown report. Use report=location or report=employee.");

            var connectionString = _config.GetConnectionString("DefaultConnection");
            var data = new DataTable();

            using (var conn = new SqlConnection(connectionString))
            {
                await conn.OpenAsync();
                using var cmd = new SqlCommand(def.Proc, conn)
                {
                    CommandType = CommandType.StoredProcedure,
                    CommandTimeout = 900,
                };
                cmd.Parameters.Add(new SqlParameter("@AsOfDate", (object?)asOfDate?.Date ?? DBNull.Value));
                if (def.HasBatch)
                    cmd.Parameters.Add(new SqlParameter("@BatchSize", 8000));

                using var reader = await cmd.ExecuteReaderAsync();
                data.Load(reader);
            }

            using var wb = new XLWorkbook();
            var ws = wb.Worksheets.Add(report.Equals("location", StringComparison.OrdinalIgnoreCase) ? "LOC._WISE" : "EMP._WISE");

            // header row
            for (int c = 0; c < data.Columns.Count; c++)
            {
                var cell = ws.Cell(1, c + 1);
                cell.Value = data.Columns[c].ColumnName;
                cell.Style.Font.Bold = true;
            }
            // data rows
            for (int r = 0; r < data.Rows.Count; r++)
            {
                for (int c = 0; c < data.Columns.Count; c++)
                {
                    var val = data.Rows[r][c];
                    var cell = ws.Cell(r + 2, c + 1);
                    if (val == DBNull.Value || val == null)
                    {
                        // leave blank
                    }
                    else if (val is DateTime dt)
                    {
                        // standard display date format DD-MMM-YY (e.g. 17-Jun-26)
                        cell.Value = dt;
                        cell.Style.DateFormat.Format = "dd-mmm-yy";
                    }
                    else
                    {
                        cell.Value = XLCellValue.FromObject(val);
                    }
                }
            }
            ws.Columns().AdjustToContents();

            using var ms = new MemoryStream();
            wb.SaveAs(ms);

            var stamp = (asOfDate?.Date ?? DateTime.Today).ToString("yyyy-MM-dd");
            var fileName = $"{def.FilePrefix}{stamp}.xlsx";
            return File(ms.ToArray(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", fileName);
        }
    }
}
