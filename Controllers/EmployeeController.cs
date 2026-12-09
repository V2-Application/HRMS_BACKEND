using ClosedXML.Excel;
using DocumentFormat.OpenXml.Bibliography;
using DocumentFormat.OpenXml.Wordprocessing;
using HRMSAPI.Data;
using HRMSAPI.DTO;
using HRMSAPI.Extension;
using HRMSAPI.Implementation;
using HRMSAPI.Interfaces;
using MailKit.Search;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.HttpResults;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using Roomsy.DTOS.GenericsResponses;
using System.Data;
using System.Security.Claims;

namespace HRMSAPI.Controllers
{
    [Route("api/[controller]")]
    [ApiController]
    [Authorize]
    // NOTE: controller-level RequirePageAccess removed — endpoints like
    // GetEmployee/{id} and SearchEmployee are called by MyProfile, dropdowns,
    // and many other non-/employees/list pages. Apply per-method gates to
    // admin-only actions (list/bulk/upload) when needed.
    public class EmployeeController : ControllerBase
    {
        public readonly HRMSContext _context;
        private readonly string savePath = Path.Combine("wwwroot");
        private readonly IEmployeeService _uow;
        private readonly ILogger<EmployeeController> _logger;


        public EmployeeController(HRMSContext context, IEmployeeService uow, ILogger<EmployeeController> logger)
        {
            _uow = uow;
            _context = context;
            _logger = logger;
        }

        [HttpGet("GetEmployee"), Authorize]
        public async Task<IActionResult> Get(int pageNumber = 1, int pageSize = 10, string searchTerm = "")
        {
            var identity = HttpContext.User.Identity as ClaimsIdentity;
            if (identity == null)
                return BadRequest("Authentication Fails");
            else
            {
                var (employees, totalCount, currentPageNumber) = await _uow.EmployeeList(pageNumber, pageSize, searchTerm);
                return Ok(new
                {
                    Employees = employees,
                    TotalCount = totalCount,
                    CurrentPageNumber = currentPageNumber
                });
            }
        }
        [HttpGet("GetActiveEmployeesWithStoreFlag")]
        [AllowAnonymous]   // keeps the class-level [Authorize] off; access is enforced by the filter below
        [RequireLoginOrApiKey(EmployeeDataAccess.EmployeesMasterPage)]   // was fully anonymous until 19-Oct-2026
        public async Task<IActionResult> GetActiveEmployeesWithStoreFlag()
        {
            var data = await (from e in _context.tblEmployees
                               join l in _context.tblLocations on e.LocationId equals l.LocationId into locJoin
                               from l in locJoin.DefaultIfEmpty()
                               where e.IsActive == true
                               select new EmployeeStoreFlagDTO
                               {
                                   Ecode = e.Ecode,
                                   EmployeeName = e.FULL_NAME,
                                   StoreCode = l.STCode,
                                   StoreName = l.LocationName,
                                   IsStore = (l != null && e.Ecode == l.STCode) ? 1 : 0
                               }).ToListAsync();

            return Ok(data);
        }

        [HttpGet("GetStoresWhereEcodeIsStore")]
        [AllowAnonymous]
        public async Task<IActionResult> GetStoresWhereEcodeIsStore()
        {
            var data = await (from e in _context.tblEmployees
                               join l in _context.tblLocations on e.LocationId equals l.LocationId
                               where e.IsActive == true && e.Ecode == l.STCode
                               select new
                               {
                                   StoreCode = l.STCode,
                                   StoreName = l.LocationName
                               }).Distinct().ToListAsync();

            return Ok(data);
        }

        [HttpGet("SearchEmployee")]
        public async Task<IActionResult> SearchEmployee([FromQuery] string searchTerm = "", [FromQuery] string? email = null, [FromQuery(Name = "designation")] string? designationName = null)
        {
            //var identity = HttpContext.User.Identity as ClaimsIdentity;
            //if (identity == null)
            //    return BadRequest("Authentication Fails");

            //else
            //{
                // Call the service to get the search results without pagination
                var employees = await _uow.EmployeeSearchList(searchTerm, email, designationName);
                return Ok(new { Employees = employees.Employees });
            //}
        }
        // Read-only enrichment: pulls each employee's latest approved-resignation
        // row (LastUpdatedBy = the approver's ecode at the time of action), the
        // approver's full name via a self-join on tblEmployee, and LastUpdatedOn
        // (the timestamp the approve action ran). No writes.
        private async Task<Dictionary<string, (string? Date, string? Ecode, string? Name, string? ApprovedOn)>> GetResignationApproverMap(System.Data.Common.DbConnection conn)
        {
            var dict = new Dictionary<string, (string?, string?, string?, string?)>(StringComparer.OrdinalIgnoreCase);
            using var cmd = conn.CreateCommand();
            cmd.CommandText = @"
WITH latest AS (
    SELECT s.EmployeeId, s.ResignationDate, s.LastUpdatedBy, s.LastUpdatedOn,
           ROW_NUMBER() OVER (PARTITION BY s.EmployeeId ORDER BY s.EmployeeSeprationId DESC) AS rn
    FROM tblEmployeeSepration s
    WHERE (s.IsApprovedByManager = 1 OR s.IsApprovedByHR = 1)
)
SELECT e.Ecode,
       CONVERT(varchar(10), l.ResignationDate, 23)                                              AS ResignationDate,
       l.LastUpdatedBy                                                                          AS ApproverEcode,
       LTRIM(RTRIM(ISNULL(a.FirstName, '') + ' ' + ISNULL(a.MiddleName, '') + ' ' + ISNULL(a.LastName, ''))) AS ApproverName,
       CONVERT(varchar(19), l.LastUpdatedOn, 120)                                                AS ApprovedOn
FROM latest l
JOIN tblEmployee e ON e.EmployeeId = l.EmployeeId
LEFT JOIN tblEmployee a ON a.Ecode = l.LastUpdatedBy
WHERE l.rn = 1";

            using var rdr = await cmd.ExecuteReaderAsync();
            while (await rdr.ReadAsync())
            {
                var ec = rdr.IsDBNull(0) ? null : rdr.GetString(0);
                if (string.IsNullOrEmpty(ec)) continue;
                var dt = rdr.IsDBNull(1) ? null : rdr.GetString(1);
                var apEc = rdr.IsDBNull(2) ? null : rdr.GetString(2);
                var apNm = rdr.IsDBNull(3) ? null : rdr.GetString(3);
                var apOn = rdr.IsDBNull(4) ? null : rdr.GetString(4);
                if (!string.IsNullOrWhiteSpace(apNm) && apNm.Replace(" ", "").Length == 0) apNm = null;
                // Legacy data: some historical rows have a raw typed name (not an Ecode) in
                // LastUpdatedBy, so the self-join above can't resolve it. Fall back to showing
                // that raw text as the approver's name rather than leaving it blank — it's
                // still better signal than nothing, even though we can't confirm the Ecode.
                if (apNm == null && !string.IsNullOrWhiteSpace(apEc) && !string.Equals(apEc, ec, StringComparison.OrdinalIgnoreCase))
                {
                    apNm = apEc;
                    apEc = null;
                }
                dict[ec] = (dt, apEc, apNm, apOn);
            }
            return dict;
        }

        // Read-only enrichment: pulls each employee's latest resignation record's Type,
        // Notice Period, employee/manager/HR remarks, absconding flag, and an explicit
        // Approved/Rejected/Pending status — mirroring EmployeeSeparationService's own
        // status derivation so the report matches what the approval screens show. No writes.
        private async Task<Dictionary<string, (string? Type, string? Status, string? Remarks, string? ManagerRemarks, string? HRRemarks, string? NoticePeriod, string? IsAbscond)>> GetResignationDetailsMap(System.Data.Common.DbConnection conn)
        {
            var dict = new Dictionary<string, (string?, string?, string?, string?, string?, string?, string?)>(StringComparer.OrdinalIgnoreCase);
            using var cmd = conn.CreateCommand();
            cmd.CommandText = @"
WITH latest AS (
    SELECT s.*, ROW_NUMBER() OVER (PARTITION BY s.EmployeeId ORDER BY s.EmployeeSeprationId DESC) AS rn
    FROM tblEmployeeSepration s
)
SELECT e.Ecode,
       rt.ResignationTypeName,
       CASE
           WHEN l.IsRevoked = 1 THEN 'Revoked'
           WHEN l.IsApprovedByManager = 1 AND l.IsApprovedByHR = 1 THEN 'Approved'
           WHEN l.IsApprovedByManager = 0 OR l.IsApprovedByHR = 0 THEN 'Rejected'
           ELSE 'Pending'
       END AS Status,
       l.Remarks,
       l.ManagerRemarks,
       l.HRRemarks,
       CAST(l.NoticePeriod AS VARCHAR(20)) AS NoticePeriod,
       CASE WHEN l.IsAbscond = 1 THEN 'Yes' ELSE 'No' END AS IsAbscond
FROM latest l
JOIN tblEmployee e ON e.EmployeeId = l.EmployeeId
LEFT JOIN tblResignationType rt ON rt.ResignationTypeId = l.ResignationTypeId
WHERE l.rn = 1";

            using var rdr = await cmd.ExecuteReaderAsync();
            while (await rdr.ReadAsync())
            {
                var ec = rdr.IsDBNull(0) ? null : rdr.GetString(0);
                if (string.IsNullOrEmpty(ec)) continue;
                string? S(int i) => rdr.IsDBNull(i) ? null : rdr.GetString(i);
                dict[ec] = (S(1), S(2), S(3), S(4), S(5), S(6), S(7));
            }
            return dict;
        }

        // Ecode -> how the employee was inactivated: the option picked in the inactivation modal
        // (Resignation / Blacklist / Absconding / Termination), its sub-reason, and when. Read-only.
        //
        // The option is not stored in one column; it is reconstructed from the employee's LATEST
        // inactivation row in tblEmployeeActiveInActiveHistories (ActionPerformed = 'False'):
        //   Blacklist  = BlackListReasonId present
        //   Absconding = AbscondingReasonId present, or ResignationTypeId = 10
        //   Termination = ResignationTypeId = 3 (Termination option, or Bulk Inactivate type);
        //                 the reason is the Remarks typed with it
        //   Resignation = otherwise (sub-reason = tblEmployee.DOL_Reason -> ReasonForLeaving,
        //                 else the tblResignationType chosen in Bulk Inactivate)
        // Only filled for employees who are inactive now. Older inactivations that predate the
        // history table fall back to the latest separation record (IsAbscond -> Absconding,
        // otherwise Resignation); employees with neither stay blank.
        private async Task<Dictionary<string, (string? Type, string? Reason, string? On)>> GetInactivationTypeMap(System.Data.Common.DbConnection conn)
        {
            var dict = new Dictionary<string, (string?, string?, string?)>(StringComparer.OrdinalIgnoreCase);
            using var cmd = conn.CreateCommand();
            cmd.CommandTimeout = 0;
            cmd.CommandText = @"
WITH h AS (
    SELECT x.EmpId, x.BlackListReasonId, x.AbscondingReasonId, x.ResignationTypeId, x.CreatedOn, x.Remarks,
           ROW_NUMBER() OVER (PARTITION BY x.EmpId ORDER BY x.Id DESC) AS rn
    FROM dbo.tblEmployeeActiveInActiveHistories x
    WHERE x.ActionPerformed IN ('False', '0') AND ISNULL(x.IsDeleted, 0) = 0  -- nvarchar column
),
s AS (
    SELECT y.EmployeeId, y.IsAbscond, y.ResignationTypeId,
           ROW_NUMBER() OVER (PARTITION BY y.EmployeeId ORDER BY y.EmployeeSeprationId DESC) AS rn
    FROM dbo.tblEmployeeSepration y
)
SELECT e.Ecode,
       CASE WHEN h.EmpId IS NOT NULL THEN
                CASE WHEN h.BlackListReasonId IS NOT NULL THEN 'Blacklist'
                     WHEN h.AbscondingReasonId IS NOT NULL OR h.ResignationTypeId = 10 THEN 'Absconding'
                     WHEN h.ResignationTypeId = 3 THEN 'Termination'
                     ELSE 'Resignation' END
            WHEN s.EmployeeId IS NOT NULL THEN
                CASE WHEN s.IsAbscond = 1 OR s.ResignationTypeId = 10 THEN 'Absconding'
                     WHEN s.ResignationTypeId = 3 THEN 'Termination'
                     ELSE 'Resignation' END
            ELSE 'Resignation'   -- older separations with no inactivation / resignation record
       END AS InactivationType,
       CASE WHEN h.EmpId IS NULL THEN NULL
            WHEN h.BlackListReasonId IS NOT NULL THEN br.BlacklistReasonName
            WHEN h.AbscondingReasonId IS NOT NULL OR h.ResignationTypeId = 10 THEN ar.AbscondingReasonName
            WHEN h.ResignationTypeId = 3 THEN NULLIF(LTRIM(RTRIM(h.Remarks)), '')
            ELSE COALESCE(rl.ReasonForLeaving, rt.ResignationTypeName) END AS InactivationReason,
       CONVERT(VARCHAR(10), h.CreatedOn, 105) AS InactivatedOn
FROM dbo.tblEmployee e
LEFT JOIN h ON h.EmpId = CAST(e.EmployeeId AS VARCHAR(20)) AND h.rn = 1
LEFT JOIN s ON s.EmployeeId = e.EmployeeId AND s.rn = 1
LEFT JOIN dbo.tblBlacklistReason br ON br.BlacklistReasonId = h.BlackListReasonId
LEFT JOIN dbo.tblAbscondingReason ar ON ar.AbscondingReasonId = h.AbscondingReasonId
LEFT JOIN dbo.ReasonForLeaving rl ON rl.ReasonID = e.DOL_Reason
LEFT JOIN dbo.tblResignationType rt ON rt.ResignationTypeId = h.ResignationTypeId
WHERE e.IsActive = 0 AND e.Ecode IS NOT NULL";

            using var rdr = await cmd.ExecuteReaderAsync();
            while (await rdr.ReadAsync())
            {
                var ec = rdr.IsDBNull(0) ? null : rdr.GetString(0)?.Trim();
                if (string.IsNullOrEmpty(ec)) continue;
                string? S(int i) => rdr.IsDBNull(i) ? null : rdr.GetString(i);
                dict[ec] = (S(1), S(2), S(3));
            }
            return dict;
        }

        // Builds a map of Ecode -> (subDept1, subDept2, subDept3) names from tblEmployee +
        // tblSubDepartment. Read-only; used to enrich Employee Master report downloads.
        /// <summary>
        /// Ecode -> HR job-role name (dbo.tblRoleMaster via tblEmployee.RoleMasterId), for the
        /// "Role" column in the employee master export.
        ///
        /// This is the RECORDED choice, not the live portal/RBAC assignment. The proc
        /// returns that one as "Role Name" (with "Employee Role ID") from
        /// tblEmployeeRole, and the export relabels it "V2 Parivar Role"; the two can
        /// legitimately differ, so both are carried.
        /// </summary>
        private async Task<Dictionary<string, string>> GetEmployeeHrRoleNameMapByEcode(System.Data.Common.DbConnection conn)
        {
            var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

            using var cmd = conn.CreateCommand();
            cmd.CommandText = @"
                SELECT e.Ecode, r.RoleName
                FROM dbo.tblEmployee e
                JOIN dbo.tblRoleMaster r ON r.RoleMasterId = e.RoleMasterId
                WHERE e.Ecode IS NOT NULL";
            cmd.CommandTimeout = 0;

            using var rdr = await cmd.ExecuteReaderAsync();
            while (await rdr.ReadAsync())
            {
                var ec = (rdr["Ecode"] as string)?.Trim();
                var roleName = (rdr["RoleName"] as string)?.Trim();
                if (string.IsNullOrWhiteSpace(ec) || string.IsNullOrWhiteSpace(roleName)) continue;

                result[ec] = roleName;
            }

            return result;
        }

        // Spouse name + Family Member Detail rows per employee, for the export. Same rows the
        // profile shows: tblFamily.CID = CandidateId (or EmployeeId when there is none), active and
        // not deleted. Read-only.
        private sealed class FamilyExportInfo
        {
            public string? SpouseName;
            public DateTime? FatherDob, MotherDob, SpouseDob;
            public List<(string Name, string Relation, DateTime? Dob)> Children = new();
        }

        private async Task<Dictionary<string, FamilyExportInfo>> GetFamilyExportMapByEcode(System.Data.Common.DbConnection conn)
        {
            var result = new Dictionary<string, FamilyExportInfo>(StringComparer.OrdinalIgnoreCase);
            var placeholders = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { "NA", "N/A", "N.A.", "NONE", "NIL", "-", "NULL" };

            using var cmd = conn.CreateCommand();
            cmd.CommandText = @"
                SELECT e.Ecode, e.[Husband Name] AS SpouseName,
                       f.ID AS FamilyId, f.[Family Member Name] AS MemberName, f.Relation, f.DOB
                FROM dbo.tblEmployee e
                LEFT JOIN dbo.tblFamily f
                       ON f.CID = CASE WHEN e.CandidateId > 0 THEN e.CandidateId ELSE e.EmployeeId END
                      AND f.IsActive = 1 AND f.IsDeleted = 0
                WHERE e.Ecode IS NOT NULL
                ORDER BY e.Ecode, f.ID";
            cmd.CommandTimeout = 0;

            using var rdr = await cmd.ExecuteReaderAsync();
            while (await rdr.ReadAsync())
            {
                var ec = (rdr["Ecode"] as string)?.Trim();
                if (string.IsNullOrWhiteSpace(ec)) continue;
                if (!result.TryGetValue(ec, out var info))
                {
                    info = new FamilyExportInfo();
                    var sp = (rdr["SpouseName"] as string)?.Trim();
                    info.SpouseName = string.IsNullOrEmpty(sp) || placeholders.Contains(sp) ? null : sp;
                    result[ec] = info;
                }
                if (rdr["FamilyId"] == DBNull.Value) continue;

                var name = (rdr["MemberName"] as string)?.Trim() ?? "";
                var rel = ((rdr["Relation"] as string) ?? "").Trim();
                DateTime? dob = rdr["DOB"] == DBNull.Value ? null : (DateTime)rdr["DOB"];
                switch (rel.ToLowerInvariant())
                {
                    case "father": info.FatherDob ??= dob; break;
                    case "mother": info.MotherDob ??= dob; break;
                    case "spouse": case "wife": case "husband":
                        info.SpouseDob ??= dob;
                        if (info.SpouseName == null && name.Length > 0 && !placeholders.Contains(name)) info.SpouseName = name;
                        break;
                    case "son": case "daughter": case "child":
                        info.Children.Add((name, char.ToUpperInvariant(rel[0]) + rel.Substring(1).ToLowerInvariant(), dob));
                        break;
                }
            }
            return result;
        }

        private async Task<Dictionary<string, (string? n1, string? n2, string? n3)>> GetSubDeptNameMapByEcode(System.Data.Common.DbConnection conn)
        {
            var result = new Dictionary<string, (string?, string?, string?)>(StringComparer.OrdinalIgnoreCase);
            var emp = new List<(string ec, int? s1, int? s2, int? s3)>();
            var subIds = new HashSet<int>();
            using (var cmd = conn.CreateCommand())
            {
                cmd.CommandText = "SELECT Ecode, SubDepartmentId1, SubDepartmentId2, SubDepartmentId3 FROM dbo.tblEmployee WHERE SubDepartmentId1 IS NOT NULL OR SubDepartmentId2 IS NOT NULL OR SubDepartmentId3 IS NOT NULL";
                cmd.CommandTimeout = 0;
                using var rdr = await cmd.ExecuteReaderAsync();
                while (await rdr.ReadAsync())
                {
                    var ec = rdr["Ecode"] as string;
                    if (string.IsNullOrWhiteSpace(ec)) continue;
                    int? Gid(string c) => rdr[c] == DBNull.Value ? (int?)null : Convert.ToInt32(rdr[c]);
                    var s1 = Gid("SubDepartmentId1"); var s2 = Gid("SubDepartmentId2"); var s3 = Gid("SubDepartmentId3");
                    emp.Add((ec.Trim(), s1, s2, s3));
                    if (s1.HasValue) subIds.Add(s1.Value);
                    if (s2.HasValue) subIds.Add(s2.Value);
                    if (s3.HasValue) subIds.Add(s3.Value);
                }
            }
            var names = new Dictionary<int, string>();
            if (subIds.Count > 0)
            {
                using var cmd2 = conn.CreateCommand();
                cmd2.CommandText = $"SELECT SubDepartmentId, SubDepartmentName FROM dbo.tblSubDepartment WHERE SubDepartmentId IN ({string.Join(",", subIds)})";
                using var rdr2 = await cmd2.ExecuteReaderAsync();
                while (await rdr2.ReadAsync())
                    names[Convert.ToInt32(rdr2["SubDepartmentId"])] = rdr2["SubDepartmentName"] as string ?? "";
            }
            string NameOf(int? id) => id.HasValue && names.TryGetValue(id.Value, out var v) ? v : "";
            foreach (var e in emp)
                result[e.ec] = (NameOf(e.s1), NameOf(e.s2), NameOf(e.s3));
            return result;
        }

        // Builds a map of Ecode -> (StoreCode, StoreName) for each employee's MOST RECENT punch,
        // resolved from tblAttendancePunchLocation (raw device location) via
        // tblBiomaxAttendanceLocationMap (device -> STCode) and tblLocation (STCode -> name).
        // Read-only. One row per employee.
        //
        // This used to load every punch ever recorded, keyed on (Ecode, AttendanceDate):
        // 1,116,612 entries on prod against 19,017 here, roughly 200-275 MB of dictionary. It grew
        // daily and eventually made the employee-master export die with OutOfMemoryException at
        // ANY scope, because the map is built regardless of how few employees are exported.
        //
        // Dropping the date from the key also INCREASES coverage, which is why it is keyed this
        // way rather than date-windowed. Measured on prod:
        //     old, full history, matched on exact (Ecode, Last Punch Date) -> 10,996 employees
        //     new, keyed on Ecode alone                                    -> 19,017 employees
        // The export's Last Punch Date comes from tblEmployeeMultiPunches, whose latest date often
        // differs from this table's, so the exact-date match silently missed ~42% of employees.
        // In practice the only date that ever matched was the newest one, so all the older rows
        // were pure dead weight. A 60-day window was considered and rejected: it still leaves
        // 645,466 entries (only -42%) and would blank the column for anyone who left earlier.
        private async Task<Dictionary<string, (string? StoreCode, string? StoreName)>> GetLastPunchLocationMap(System.Data.Common.DbConnection conn)
        {
            var result = new Dictionary<string, (string?, string?)>(StringComparer.OrdinalIgnoreCase);
            if (await ObjectMissingAsync(conn, "dbo.tblAttendancePunchLocation")) return result;

            using var cmd = conn.CreateCommand();
            cmd.CommandTimeout = 300;
            cmd.CommandText = @"
WITH LastPunch AS (
    SELECT p.ECode, p.AttendanceDate, p.PunchLocation,
           ROW_NUMBER() OVER (PARTITION BY p.ECode
                              ORDER BY p.AttendanceDate DESC, p.PunchTime DESC) AS rn
    FROM dbo.tblAttendancePunchLocation p
)
SELECT l.ECode, l.AttendanceDate, m.STCode, loc.LocationName
FROM LastPunch l
LEFT JOIN dbo.tblBiomaxAttendanceLocationMap m ON m.IsDeleted = 0 AND m.DeviceLocation = l.PunchLocation
LEFT JOIN dbo.tblLocation loc ON loc.STCode = m.STCode
WHERE l.rn = 1;";
            using var rdr = await cmd.ExecuteReaderAsync();
            while (await rdr.ReadAsync())
            {
                var ec = rdr["ECode"] as string;
                if (string.IsNullOrWhiteSpace(ec)) continue;
                result[ec.Trim()] = (rdr["STCode"] as string, rdr["LocationName"] as string);
            }
            return result;
        }

        private static async Task<bool> ObjectMissingAsync(System.Data.Common.DbConnection conn, string obj)
        {
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "SELECT CASE WHEN OBJECT_ID(@o) IS NULL THEN 1 ELSE 0 END";
            var p = cmd.CreateParameter();
            p.ParameterName = "@o";
            p.Value = obj;
            cmd.Parameters.Add(p);
            return Convert.ToInt32(await cmd.ExecuteScalarAsync()) == 1;
        }

        // Runs the main export proc on its own connection and loads the result into a DataTable.
        // Split out so it can run concurrently with the independent enrichment lookups below.
        private async Task<DataTable> LoadEmployeeExcelDataTableAsync(SqlConnection conn, bool isActive, bool allEmployee, int companyId)
        {
            using var command = conn.CreateCommand();
            //command.CommandText = "GetEmployeeDetailsforexcel";
            // _new_1: shows the LATEST attachment (the old proc's MAX(Attachment) sorted the
            // file path alphabetically, and paths start ddMMyyyy, so a newer file could lose)
            // and adds the NOC certificate columns. The previous proc is left in place
            // untouched, so reverting is a one-word change.
            command.CommandText = "GetEmployeeDetailsforexcel_Ishu_new_1";
            command.CommandType = CommandType.StoredProcedure;
            command.CommandTimeout = 600; // 10 min — full-tenant pulls can take minutes

            command.Parameters.Add(new SqlParameter("@IsActive", SqlDbType.Bit) { Value = isActive });
            command.Parameters.Add(new SqlParameter("@AllEmployee", SqlDbType.Bit) { Value = allEmployee });
            command.Parameters.Add(new SqlParameter("@CompanyId", SqlDbType.Int) { Value = companyId });

            using var reader = await command.ExecuteReaderAsync();
            var dataTable = new DataTable();
            dataTable.Load(reader);
            return dataTable;
        }

        [HttpGet("download-excel")]
        public async Task<IActionResult> DownloadEmployeeExcel(bool isActive = true, bool allEmployee = false, int companyId = 0)
        {
            try
            {
                var connStr = _context.Database.GetConnectionString();

                // The main proc pull and the 4 independent enrichment lookups used to run fully
                // serially on one shared connection (main proc -> approver query -> resignation
                // details -> sub-dept names -> punch location), which on a large tenant pull adds
                // up to a single very long request — exactly the shape that trips an upstream
                // idle/response timeout (seen in prod as a misleading "CORS error", since the
                // connection gets killed before any response/CORS headers can be sent). None of
                // these 5 queries depend on each other, so they now run concurrently, each on its
                // own connection. Same proc, same side-query SQL, same output — just no longer
                // serialized. No stored procedures or data were changed.
                await using var mainConn = new SqlConnection(connStr);
                await using var approverConn = new SqlConnection(connStr);
                await using var detailsConn = new SqlConnection(connStr);
                await using var subDeptConn = new SqlConnection(connStr);
                await using var punchConn = new SqlConnection(connStr);
                await using var roleConn = new SqlConnection(connStr);
                await using var familyConn = new SqlConnection(connStr);
                await using var inactTypeConn = new SqlConnection(connStr);

                await Task.WhenAll(
                    mainConn.OpenAsync(), approverConn.OpenAsync(), detailsConn.OpenAsync(),
                    subDeptConn.OpenAsync(), punchConn.OpenAsync(), roleConn.OpenAsync(), familyConn.OpenAsync(),
                    inactTypeConn.OpenAsync());

                var dataTableTask = LoadEmployeeExcelDataTableAsync(mainConn, isActive, allEmployee, companyId);
                var approverMapTask = GetResignationApproverMap(approverConn);
                var resignationDetailsMapTask = GetResignationDetailsMap(detailsConn);
                var subDeptMapTask = GetSubDeptNameMapByEcode(subDeptConn);
                var punchLocationMapTask = GetLastPunchLocationMap(punchConn);
                var hrRoleNameMapTask = GetEmployeeHrRoleNameMapByEcode(roleConn);
                var familyMapTask = GetFamilyExportMapByEcode(familyConn);
                var inactTypeMapTask = GetInactivationTypeMap(inactTypeConn);

                await Task.WhenAll(dataTableTask, approverMapTask, resignationDetailsMapTask, subDeptMapTask, punchLocationMapTask, hrRoleNameMapTask, familyMapTask, inactTypeMapTask);

                var dataTable = dataTableTask.Result;
                var approverMap = approverMapTask.Result;
                var resignationDetailsMap = resignationDetailsMapTask.Result;
                var subDeptMap = subDeptMapTask.Result;
                var punchLocationMap = punchLocationMapTask.Result;
                var hrRoleNameMap = hrRoleNameMapTask.Result;
                var familyMap = familyMapTask.Result;

                // Always show Bank Name / IFSC Code / PAN No. in UPPERCASE in the export.
                foreach (var colName in new[] { "Name of Bank", "IFSC Code", "PAN No." })
                {
                    var col = dataTable.Columns.Cast<DataColumn>()
                        .FirstOrDefault(c => string.Equals(c.ColumnName, colName, StringComparison.OrdinalIgnoreCase));
                    if (col == null || col.DataType != typeof(string)) continue;
                    // Columns loaded from a stored proc via DataTable.Load can be marked
                    // ReadOnly, which makes in-place assignment throw. Clear it first.
                    col.ReadOnly = false;
                    foreach (DataRow row in dataTable.Rows)
                    {
                        var v = row[col]?.ToString();
                        if (!string.IsNullOrWhiteSpace(v))
                            row[col] = v.Trim().ToUpperInvariant();
                    }
                }

                // Enrich with resignation approver columns (read-only side query, fetched above).
                // Adds: "Resignation Approved By Ecode" + "Resignation Approved By Name".
                // Existing "Resignation Date" column (returned by the SP) is left untouched.
                var ecodeColumn = dataTable.Columns.Contains("Employee Code") ? "Employee Code"
                                  : dataTable.Columns.Contains("EmployeeCode") ? "EmployeeCode"
                                  : dataTable.Columns.Contains("Ecode") ? "Ecode" : null;
                if (ecodeColumn != null)
                {
                    if (!dataTable.Columns.Contains("Resignation Approved By Ecode"))
                        dataTable.Columns.Add("Resignation Approved By Ecode", typeof(string));
                    if (!dataTable.Columns.Contains("Resignation Approved By Name"))
                        dataTable.Columns.Add("Resignation Approved By Name", typeof(string));
                    if (!dataTable.Columns.Contains("Resignation Approved On"))
                        dataTable.Columns.Add("Resignation Approved On", typeof(string));
                    foreach (DataRow row in dataTable.Rows)
                    {
                        var ec = row[ecodeColumn]?.ToString();
                        if (!string.IsNullOrEmpty(ec) && approverMap.TryGetValue(ec, out var info))
                        {
                            row["Resignation Approved By Ecode"] = info.Ecode ?? (object)DBNull.Value;
                            row["Resignation Approved By Name"] = info.Name ?? (object)DBNull.Value;
                            row["Resignation Approved On"] = info.ApprovedOn ?? (object)DBNull.Value;
                        }
                    }
                }

                // Enrich with resignation type/status/remarks (read-only side query, fetched above).
                // Adds: "Resignation Type", "Resignation Status", "Resignation Remarks",
                // "Manager Remarks", "HR Remarks", "Notice Period", "Is Absconding".
                if (ecodeColumn != null)
                {
                    foreach (var colName in new[] { "Resignation Type", "Resignation Status", "Resignation Remarks", "Manager Remarks", "HR Remarks", "Notice Period", "Is Absconding" })
                    {
                        if (!dataTable.Columns.Contains(colName))
                            dataTable.Columns.Add(colName, typeof(string));
                    }
                    foreach (DataRow row in dataTable.Rows)
                    {
                        var ec = row[ecodeColumn]?.ToString();
                        if (!string.IsNullOrEmpty(ec) && resignationDetailsMap.TryGetValue(ec, out var rd))
                        {
                            row["Resignation Type"] = rd.Type ?? (object)DBNull.Value;
                            row["Resignation Status"] = rd.Status ?? (object)DBNull.Value;
                            row["Resignation Remarks"] = rd.Remarks ?? (object)DBNull.Value;
                            row["Manager Remarks"] = rd.ManagerRemarks ?? (object)DBNull.Value;
                            row["HR Remarks"] = rd.HRRemarks ?? (object)DBNull.Value;
                            row["Notice Period"] = rd.NoticePeriod ?? (object)DBNull.Value;
                            row["Is Absconding"] = rd.IsAbscond ?? (object)DBNull.Value;
                        }
                    }
                }

                // Separated employees: "Resignation Type" = the option they were inactivated with --
                // Resignation / Absconding / Blacklist / Termination (01-Dec-2026, was the resignation
                // application's type, blank for most). That old value moves to "Resignation Application
                // Type". Followed by "Inactivation Reason" and "Inactivated On". Active employees keep
                // their resignation application's type (e.g. a pending resignation).
                if (ecodeColumn != null)
                {
                    var inactTypeMap = inactTypeMapTask.Result;
                    foreach (var c in new[] { "Resignation Type", "Resignation Application Type", "Inactivation Reason", "Inactivated On" })
                        if (!dataTable.Columns.Contains(c)) dataTable.Columns.Add(c, typeof(string));
                    foreach (DataRow row in dataTable.Rows)
                    {
                        var ec = row[ecodeColumn]?.ToString()?.Trim();
                        row["Resignation Application Type"] = row["Resignation Type"];
                        if (!string.IsNullOrEmpty(ec) && inactTypeMap.TryGetValue(ec, out var it))
                        {
                            row["Resignation Type"] = it.Type ?? (object)DBNull.Value;
                            row["Inactivation Reason"] = it.Reason ?? (object)DBNull.Value;
                            row["Inactivated On"] = it.On ?? (object)DBNull.Value;
                        }
                    }
                    int at = dataTable.Columns["Resignation Type"].Ordinal + 1;
                    foreach (var c in new[] { "Inactivation Reason", "Inactivated On", "Resignation Application Type" })
                        dataTable.Columns[c].SetOrdinal(Math.Min(at++, dataTable.Columns.Count - 1));
                }

                // The HR job role recorded against the employee (dbo.tblRoleMaster via
                // tblEmployee.RoleMasterId). Adds "Role" right after Designation,
                // where the other official fields sit.
                //
                // Naming, agreed with the business: this recorded pick is "Role", and
                // the LIVE RBAC assignment the proc returns as "Role Name" is renamed
                // to "V2 Parivar Role" below, because that is what it actually is. The
                // two can differ, so the export deliberately carries both.
                if (ecodeColumn != null)
                {
                    if (!dataTable.Columns.Contains("Role"))
                        dataTable.Columns.Add("Role", typeof(string));

                    foreach (DataRow row in dataTable.Rows)
                    {
                        var ec = row[ecodeColumn]?.ToString();
                        if (!string.IsNullOrEmpty(ec) && hrRoleNameMap.TryGetValue(ec.Trim(), out var hrRoleName))
                            row["Role"] = hrRoleName;
                    }

                    var desgCol = dataTable.Columns.Cast<DataColumn>().FirstOrDefault(c =>
                        c.ColumnName.IndexOf("Designation", StringComparison.OrdinalIgnoreCase) >= 0);
                    if (desgCol != null)
                    {
                        dataTable.Columns["Role"].SetOrdinal(
                            Math.Min(desgCol.Ordinal + 1, dataTable.Columns.Count - 1));
                    }
                }

                // Spouse / children from the profile's Personal tab (read-only side query, fetched
                // above). Adds "Spouse Name", "Number of Children" and "Child N Name / Relation / DOB"
                // right after "Marital Status", and fills the proc's FATHER / MOTHER / SPOUSE DOB
                // columns (which it always returns as 'NA') from Family Member Detail.
                if (ecodeColumn != null)
                {
                    const string fmt = "dd-MM-yyyy";
                    int maxKids = Math.Min(6, familyMap.Values.Select(f => f.Children.Count).DefaultIfEmpty(0).Max());
                    var newCols = new List<string> { "Spouse Name", "Number of Children" };
                    for (int k = 1; k <= maxKids; k++)
                        newCols.AddRange(new[] { $"Child {k} Name", $"Child {k} Relation", $"Child {k} DOB" });
                    foreach (var c in newCols)
                        if (!dataTable.Columns.Contains(c)) dataTable.Columns.Add(c, typeof(string));

                    // DataTable.Load marks proc columns ReadOnly; only text columns can take a formatted date
                    var dobCols = new[] { ("FATHER DOB", 0), ("MOTHER DOB", 1), ("SPOUSE DOB", 2) }
                        .Where(x => dataTable.Columns.Contains(x.Item1) && dataTable.Columns[x.Item1].DataType == typeof(string))
                        .ToList();
                    // the proc returns these as the literal 'NA', so the column is sized to 2 characters
                    foreach (var (col, _) in dobCols) { dataTable.Columns[col].ReadOnly = false; dataTable.Columns[col].MaxLength = -1; }
                    var maritalStatusCol = dataTable.Columns.Cast<DataColumn>()
                        .FirstOrDefault(c => c.ColumnName.Equals("Marital Status", StringComparison.OrdinalIgnoreCase));

                    foreach (DataRow row in dataTable.Rows)
                    {
                        var ec = row[ecodeColumn]?.ToString()?.Trim();
                        if (string.IsNullOrEmpty(ec) || !familyMap.TryGetValue(ec, out var fam)) continue;

                        // like the profile form: spouse details only for Married (hidden when Unmarried / Divorced)
                        var married = maritalStatusCol != null &&
                            string.Equals(row[maritalStatusCol]?.ToString()?.Trim(), "MARRIED", StringComparison.OrdinalIgnoreCase);
                        row["Spouse Name"] = married ? (object?)fam.SpouseName ?? DBNull.Value : DBNull.Value;
                        row["Number of Children"] = fam.Children.Count.ToString();
                        for (int k = 0; k < Math.Min(maxKids, fam.Children.Count); k++)
                        {
                            var ch = fam.Children[k];
                            row[$"Child {k + 1} Name"] = ch.Name;
                            row[$"Child {k + 1} Relation"] = ch.Relation;
                            row[$"Child {k + 1} DOB"] = ch.Dob?.ToString(fmt) ?? (object)DBNull.Value;
                        }
                        foreach (var (col, which) in dobCols)
                        {
                            if (which == 2 && !married) continue;
                            var current = row[col]?.ToString();
                            if (!string.IsNullOrWhiteSpace(current) && current != "NA") continue; // keep a real value
                            var d = which == 0 ? fam.FatherDob : which == 1 ? fam.MotherDob : fam.SpouseDob;
                            if (d.HasValue) row[col] = d.Value.ToString(fmt);
                        }
                    }

                    var maritalCol = dataTable.Columns.Cast<DataColumn>()
                        .FirstOrDefault(c => c.ColumnName.Equals("Marital Status", StringComparison.OrdinalIgnoreCase));
                    if (maritalCol != null)
                    {
                        int at = maritalCol.Ordinal;
                        foreach (var c in newCols)
                            dataTable.Columns[c].SetOrdinal(Math.Min(++at, dataTable.Columns.Count - 1));
                    }
                }

                // Rename the proc's live RBAC column to say what it is. Header text
                // only - the column keeps its position and its values, and the proc
                // itself is untouched so every other consumer is unaffected.
                if (dataTable.Columns.Contains("Role Name") && !dataTable.Columns.Contains("V2 Parivar Role"))
                    dataTable.Columns["Role Name"].ColumnName = "V2 Parivar Role";

                // Enrich with sub-department name columns (read-only side query, fetched above),
                // resolved from tblEmployee.SubDepartmentId1/2/3 via tblSubDepartment.
                if (ecodeColumn != null)
                {
                    if (!dataTable.Columns.Contains("Sub Department 1"))
                        dataTable.Columns.Add("Sub Department 1", typeof(string));
                    if (!dataTable.Columns.Contains("Sub Department 2"))
                        dataTable.Columns.Add("Sub Department 2", typeof(string));
                    if (!dataTable.Columns.Contains("Sub Department 3"))
                        dataTable.Columns.Add("Sub Department 3", typeof(string));
                    foreach (DataRow row in dataTable.Rows)
                    {
                        var ec = row[ecodeColumn]?.ToString();
                        if (!string.IsNullOrEmpty(ec) && subDeptMap.TryGetValue(ec, out var sd))
                        {
                            row["Sub Department 1"] = (object?)sd.n1 ?? DBNull.Value;
                            row["Sub Department 2"] = (object?)sd.n2 ?? DBNull.Value;
                            row["Sub Department 3"] = (object?)sd.n3 ?? DBNull.Value;
                        }
                    }

                    // Position the sub-department columns right after the Department column
                    var deptCol = dataTable.Columns.Cast<DataColumn>().FirstOrDefault(c =>
                        c.ColumnName.IndexOf("Department", StringComparison.OrdinalIgnoreCase) >= 0 &&
                        c.ColumnName.IndexOf("Sub", StringComparison.OrdinalIgnoreCase) < 0);
                    if (deptCol != null)
                    {
                        int baseOrd = deptCol.Ordinal;
                        int max = dataTable.Columns.Count - 1;
                        dataTable.Columns["Sub Department 1"].SetOrdinal(Math.Min(baseOrd + 1, max));
                        dataTable.Columns["Sub Department 2"].SetOrdinal(Math.Min(baseOrd + 2, max));
                        dataTable.Columns["Sub Department 3"].SetOrdinal(Math.Min(baseOrd + 3, max));
                    }
                }

                // Enrich with last-punch location (read-only side query, fetched above), resolved via
                // tblAttendancePunchLocation + tblBiomaxAttendanceLocationMap + tblLocation.
                // Adds: "Last Punch Location Code", "Last Punch Location Name" — placed
                // right next to the existing "Last Punch Date" column.
                var lastPunchDateCol = dataTable.Columns.Cast<DataColumn>()
                    .FirstOrDefault(c => c.ColumnName.Equals("Last Punch Date", StringComparison.OrdinalIgnoreCase));
                if (ecodeColumn != null && lastPunchDateCol != null)
                {
                    if (!dataTable.Columns.Contains("Last Punch Location Code"))
                        dataTable.Columns.Add("Last Punch Location Code", typeof(string));
                    if (!dataTable.Columns.Contains("Last Punch Location Name"))
                        dataTable.Columns.Add("Last Punch Location Name", typeof(string));

                    // Looked up by ecode alone: the map now holds each employee's most recent
                    // punch location (see GetLastPunchLocationMap). Still gated on the row
                    // actually having a Last Punch Date, so employees who never punched stay
                    // blank exactly as before.
                    foreach (DataRow row in dataTable.Rows)
                    {
                        var ec = row[ecodeColumn]?.ToString();
                        var lastPunchText = row[lastPunchDateCol]?.ToString();
                        if (string.IsNullOrEmpty(ec) || string.IsNullOrWhiteSpace(lastPunchText)) continue;

                        if (punchLocationMap.TryGetValue(ec.Trim(), out var loc))
                        {
                            row["Last Punch Location Code"] = (object?)loc.StoreCode ?? DBNull.Value;
                            row["Last Punch Location Name"] = (object?)loc.StoreName ?? DBNull.Value;
                        }
                    }

                    int lastPunchOrd = lastPunchDateCol.Ordinal;
                    int maxOrd = dataTable.Columns.Count - 1;
                    dataTable.Columns["Last Punch Location Code"].SetOrdinal(Math.Min(lastPunchOrd + 1, maxOrd));
                    dataTable.Columns["Last Punch Location Name"].SetOrdinal(Math.Min(lastPunchOrd + 2, maxOrd));
                }

                // Build the .xlsx with a streaming OpenXML writer (SAX). For large exports
                // (~60k rows x 137 cols) this is dramatically faster and lighter than
                // ClosedXML, which holds the whole workbook in memory as objects.
                var content = BuildEmployeeExcelFast(dataTable);
                return File(
                    content,
                    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    $"EmployeeDetails_{DateTime.Now:yyyyMMdd_HHmmss}.xlsx"
                );
            }
            catch (SqlException ex)
            {
                return StatusCode(500, $"Database error: {ex.Message}");
            }
            catch (Exception ex)
            {
                return StatusCode(500, $"An error occurred: {ex.Message}");
            }
        }

        // Streaming .xlsx writer for large exports. Writes every value as an inline string
        // (all SP columns come through as text anyway), with a bold, frozen header row.
        // Uses OpenXmlWriter (SAX) so memory stays flat regardless of row count.
        private static byte[] BuildEmployeeExcelFast(System.Data.DataTable dt)
        {
            using var ms = new MemoryStream();
            using (var doc = DocumentFormat.OpenXml.Packaging.SpreadsheetDocument.Create(
                ms, DocumentFormat.OpenXml.SpreadsheetDocumentType.Workbook))
            {
                var wbPart = doc.AddWorkbookPart();

                // Minimal stylesheet: font 0 = normal, font 1 = bold; cellFormat 0 = default, 1 = bold.
                var stylesPart = wbPart.AddNewPart<DocumentFormat.OpenXml.Packaging.WorkbookStylesPart>();
                stylesPart.Stylesheet = new DocumentFormat.OpenXml.Spreadsheet.Stylesheet(
                    new DocumentFormat.OpenXml.Spreadsheet.Fonts(
                        new DocumentFormat.OpenXml.Spreadsheet.Font(),
                        new DocumentFormat.OpenXml.Spreadsheet.Font(new DocumentFormat.OpenXml.Spreadsheet.Bold())
                    ) { Count = 2U },
                    new DocumentFormat.OpenXml.Spreadsheet.Fills(
                        new DocumentFormat.OpenXml.Spreadsheet.Fill(
                            new DocumentFormat.OpenXml.Spreadsheet.PatternFill { PatternType = DocumentFormat.OpenXml.Spreadsheet.PatternValues.None })
                    ) { Count = 1U },
                    new DocumentFormat.OpenXml.Spreadsheet.Borders(
                        new DocumentFormat.OpenXml.Spreadsheet.Border()
                    ) { Count = 1U },
                    new DocumentFormat.OpenXml.Spreadsheet.CellStyleFormats(
                        new DocumentFormat.OpenXml.Spreadsheet.CellFormat()
                    ) { Count = 1U },
                    new DocumentFormat.OpenXml.Spreadsheet.CellFormats(
                        new DocumentFormat.OpenXml.Spreadsheet.CellFormat(),
                        new DocumentFormat.OpenXml.Spreadsheet.CellFormat { FontId = 1U, ApplyFont = true }
                    ) { Count = 2U }
                );
                stylesPart.Stylesheet.Save();

                var wsPart = wbPart.AddNewPart<DocumentFormat.OpenXml.Packaging.WorksheetPart>();
                using (var writer = DocumentFormat.OpenXml.OpenXmlWriter.Create(wsPart))
                {
                    writer.WriteStartElement(new DocumentFormat.OpenXml.Spreadsheet.Worksheet());

                    // Freeze the header row.
                    writer.WriteStartElement(new DocumentFormat.OpenXml.Spreadsheet.SheetViews());
                    writer.WriteStartElement(new DocumentFormat.OpenXml.Spreadsheet.SheetView { WorkbookViewId = 0U });
                    writer.WriteElement(new DocumentFormat.OpenXml.Spreadsheet.Pane
                    {
                        VerticalSplit = 1D,
                        TopLeftCell = "A2",
                        ActivePane = DocumentFormat.OpenXml.Spreadsheet.PaneValues.BottomLeft,
                        State = DocumentFormat.OpenXml.Spreadsheet.PaneStateValues.Frozen
                    });
                    writer.WriteEndElement(); // SheetView
                    writer.WriteEndElement(); // SheetViews

                    writer.WriteStartElement(new DocumentFormat.OpenXml.Spreadsheet.SheetData());

                    int colCount = dt.Columns.Count;

                    // Header row (bold).
                    writer.WriteStartElement(new DocumentFormat.OpenXml.Spreadsheet.Row());
                    for (int j = 0; j < colCount; j++)
                        WriteInlineCell(writer, dt.Columns[j].ColumnName, 1U);
                    writer.WriteEndElement();

                    // Data rows.
                    foreach (System.Data.DataRow row in dt.Rows)
                    {
                        writer.WriteStartElement(new DocumentFormat.OpenXml.Spreadsheet.Row());
                        for (int j = 0; j < colCount; j++)
                            WriteInlineCell(writer, row[j]?.ToString(), 0U);
                        writer.WriteEndElement();
                    }

                    writer.WriteEndElement(); // SheetData
                    writer.WriteEndElement(); // Worksheet
                    writer.Close();
                }

                wbPart.Workbook = new DocumentFormat.OpenXml.Spreadsheet.Workbook();
                var sheets = wbPart.Workbook.AppendChild(new DocumentFormat.OpenXml.Spreadsheet.Sheets());
                sheets.Append(new DocumentFormat.OpenXml.Spreadsheet.Sheet
                {
                    Id = wbPart.GetIdOfPart(wsPart),
                    SheetId = 1U,
                    Name = "EmployeeDetails"
                });
                wbPart.Workbook.Save();
            }
            return ms.ToArray();
        }

        private static void WriteInlineCell(DocumentFormat.OpenXml.OpenXmlWriter writer, string value, uint styleIndex)
        {
            var cell = new DocumentFormat.OpenXml.Spreadsheet.Cell
            {
                DataType = DocumentFormat.OpenXml.Spreadsheet.CellValues.InlineString
            };
            if (styleIndex != 0U) cell.StyleIndex = styleIndex;
            writer.WriteStartElement(cell);
            writer.WriteElement(new DocumentFormat.OpenXml.Spreadsheet.InlineString(
                new DocumentFormat.OpenXml.Spreadsheet.Text(SanitizeXml(value ?? string.Empty))
                {
                    Space = DocumentFormat.OpenXml.SpaceProcessingModeValues.Preserve
                }));
            writer.WriteEndElement();
        }

        // Strip characters that are invalid in XML 1.0 so the .xlsx never comes out corrupt.
        private static string SanitizeXml(string s)
        {
            if (string.IsNullOrEmpty(s)) return s;
            System.Text.StringBuilder sb = null;
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                bool ok = ch == 0x9 || ch == 0xA || ch == 0xD
                          || (ch >= 0x20 && ch <= 0xD7FF) || (ch >= 0xE000 && ch <= 0xFFFD);
                if (!ok)
                {
                    sb ??= new System.Text.StringBuilder(s, 0, i, s.Length);
                    continue;
                }
                sb?.Append(ch);
            }
            return sb?.ToString() ?? s;
        }

        [HttpGet("{id}")]
        public async Task<IActionResult> GetEmployeeById(long id)
        {
            // Full record (PAN / Aadhaar / bank): self, or Employees Master page + inside the
            // caller's scope (19-Oct-2026, see Extension/EmployeeDataAccess.cs).
            if (!await EmployeeDataAccess.CanReadEmployeeAsync(_context.Database.GetConnectionString()!, User, id))
                return StatusCode(403, new { success = false, message = "You do not have access to this employee's record." });

            var (success, employee, message) = await _uow.GetEmployeeByIdAsync(id);
            if (success)
            {
                return Ok(new { success = true, data = employee, message });
            }
            return NotFound(new { success = false, message });
        }

        [HttpPost("upsert")]
        public async Task<IActionResult> UpsertEmployee([FromForm] DCEmployeeDto employee, [FromForm] EmployeeDocs files)
        {
            var (success, message) = await _uow.UpsertEmployeeAsync(employee, files);
            return success ? Ok(new { success = true, message }) : BadRequest(new { success = false, message });
        }

        [HttpPost("statusofemployee")]
        public async Task<IActionResult> EmployeeStatus(long id, [FromQuery] string LastUpdatedBy, bool isactive = false)
        {
            var emp = await _context.tblEmployees.FindAsync(id);
            if (emp == null)
                return NotFound();

            emp.IsActive = isactive;
            emp.IsDeleted = !isactive;
            emp.LastUpdatedBy = string.IsNullOrWhiteSpace(LastUpdatedBy) ? "System" : LastUpdatedBy;
            emp.DeletedOn = DateTime.UtcNow;

            await _context.SaveChangesAsync();
            return Ok(new { success = true });
        }

        [HttpGet("GetSalaryDetailsByEcode_Web")]
        public async Task<IActionResult> GetSalaryDetailsByEcode(string ecode, string month)
        {
            try
            {
                var trimmedEcode = (ecode ?? string.Empty).Trim();
                if (trimmedEcode.Length == 0 ||
                    !(trimmedEcode.StartsWith("V", StringComparison.OrdinalIgnoreCase) ||
                      trimmedEcode.StartsWith("E", StringComparison.OrdinalIgnoreCase)))
                {
                    return BadRequest(new { message = $"Salary slip is not applicable for Ecode '{ecode}'." });
                }

                var result = await _uow.GetSalaryDetailsByEcode(ecode, month);

                if (result == null)
                    return NotFound(new { message = $"Data not found." });

                return Ok(result);
            }
            catch (SqlException ex)
            {
                return StatusCode(500, new { message = "Database error occurred.", error = ex.Message });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { message = "An unexpected error occurred.", error = ex.Message });
            }
        }

        [HttpGet("GetAllSalarySlipsDetail")]
        public async Task<IActionResult> GetAllSalarySlips([FromQuery] string month, [FromQuery] int pageNumber = 1, [FromQuery] int pageSize = 10, [FromQuery] string? searchTerm = "")
        {
            if (string.IsNullOrWhiteSpace(month))
            {
                return BadRequest("Month is required.");
            }

            try
            {
                var result = await _uow.GetAllSalarySlipsDetails(month, pageNumber, pageSize, searchTerm);
                return Ok(result);
            }
            catch (Exception ex)
            {

                return StatusCode(500, $"Internal server error: {ex.Message}");
            }
        }

        [HttpGet("GetEmployee_HoldList")]
        public async Task<IActionResult> GetEmployee_HoldList(int pageNumber = 1, int pageSize = 10, string searchTerm = "")
        {
            _logger.LogInformation("Fetching employee list with pageNumber: {PageNumber}, pageSize: {PageSize}, searchTerm: {SearchTerm}", pageNumber, pageSize, searchTerm);
            try
            {
                var identity = HttpContext.User.Identity as ClaimsIdentity;
                if (identity == null)
                {
                    _logger.LogWarning("Authentication failed: No identity provided");
                    return BadRequest("Authentication Fails");
                }

                var (employees, totalCount, currentPageNumber) = await _uow.GetEmployee_HoldList(pageNumber, pageSize, searchTerm);
                _logger.LogInformation("Employee list fetched successfully. TotalCount: {TotalCount}, CurrentPageNumber: {CurrentPageNumber}", totalCount, currentPageNumber);

                return Ok(new
                {
                    Employees = employees,
                    TotalCount = totalCount,
                    CurrentPageNumber = currentPageNumber
                });
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Error fetching employee list");
                return StatusCode(500, new { Status = false, Message = ex.Message });
            }
        }

        [HttpPost("SendOfferLetters")]
        public async Task<IActionResult> SendOfferLetters([FromQuery] string employeeIds)
        {
            try
            {
                await _uow.SendOfferLetters(employeeIds);
                return Ok("Offer letter sending process completed.");
            }
            catch (Exception ex)
            {

                return StatusCode(500, $"Internal server error: {ex.Message}");
            }
           
        }




        [HttpGet("employee-data")]
        public async Task<IActionResult> GetEmployeeData(bool isActive = true, bool allEmployee = false, int companyId = 0)
        {
            try
            {
                using (var connection = _context.Database.GetDbConnection())
                {
                    await connection.OpenAsync();
                    using (var command = connection.CreateCommand())
                    {
                        // _new_1: latest attachment + NOC columns (see LoadEmployeeExcelDataTableAsync).
                        command.CommandText = "GetEmployeeDetailsforexcel_Ishu_new_1";
                        command.CommandType = CommandType.StoredProcedure;
                        command.CommandTimeout = 600; // 10 min — full-tenant pulls can take minutes

                        // Add parameters
                        command.Parameters.Add(new SqlParameter("@IsActive", SqlDbType.Bit) { Value = isActive });
                        command.Parameters.Add(new SqlParameter("@AllEmployee", SqlDbType.Bit) { Value = allEmployee });
                        command.Parameters.Add(new SqlParameter("@CompanyId", SqlDbType.Int) { Value = companyId });

                        using (var reader = await command.ExecuteReaderAsync())
                        {
                            var employees = new List<Dictionary<string, object>>();

                            while (await reader.ReadAsync())
                            {
                                var employee = new Dictionary<string, object>();

                                for (int i = 0; i < reader.FieldCount; i++)
                                {
                                    var columnName = reader.GetName(i);
                                    var value = reader.GetValue(i);

                                    // Handle null values
                                    if (value == DBNull.Value)
                                    {
                                        employee[columnName] = null;
                                    }
                                    // Format date columns
                                    else if (columnName is "DateOfBirth" or "DOJ" or "FamilyMemberDOB"
                                            or "PreviousCompanyFrom" or "PreviousCompanyTo"
                                            or "DateOfResignation" or "DateOfLeft")
                                    {
                                        if (value is DateTime dateValue)
                                        {
                                            employee[columnName] = dateValue.ToString("dd-MM-yyyy");
                                        }
                                        else
                                        {
                                            employee[columnName] = value.ToString();
                                        }
                                    }
                                    // Format salary columns
                                    else if (columnName is "InHandSalary" or "LastCTCAnnual")
                                    {
                                        if (value is decimal decimalValue)
                                        {
                                            employee[columnName] = decimalValue;
                                        }
                                        else if (decimal.TryParse(value.ToString(), out decimal parsedDecimal))
                                        {
                                            employee[columnName] = parsedDecimal;
                                        }
                                        else
                                        {
                                            employee[columnName] = value;
                                        }
                                    }
                                    else
                                    {
                                        employee[columnName] = value;
                                    }
                                }

                                employees.Add(employee);
                            }

                            // Enrich with resignation approver fields. Read-only side
                            // query against tblEmployeeSepration + tblEmployee. Adds
                            // resignationApprovedByEcode + resignationApprovedByName per row.
                            reader.Close();
                            var approverMap = await GetResignationApproverMap(connection);
                            foreach (var emp in employees)
                            {
                                string ec = null;
                                if (emp.TryGetValue("Employee Code", out var v1) && v1 != null) ec = v1.ToString();
                                else if (emp.TryGetValue("EmployeeCode", out var v2) && v2 != null) ec = v2.ToString();
                                else if (emp.TryGetValue("Ecode", out var v3) && v3 != null) ec = v3.ToString();

                                if (!string.IsNullOrEmpty(ec) && approverMap.TryGetValue(ec, out var info))
                                {
                                    emp["resignationApprovedByEcode"] = (object)info.Ecode ?? null;
                                    emp["resignationApprovedByName"] = (object)info.Name ?? null;
                                    emp["resignationApprovedOn"] = (object)info.ApprovedOn ?? null;
                                }
                                else
                                {
                                    emp["resignationApprovedByEcode"] = null;
                                    emp["resignationApprovedByName"] = null;
                                    emp["resignationApprovedOn"] = null;
                                }
                            }

                            // Enrich with sub-department names (read-only side query).
                            var subDeptMap = await GetSubDeptNameMapByEcode(connection);
                            foreach (var emp in employees)
                            {
                                string ecSub = null;
                                if (emp.TryGetValue("Employee Code", out var s1) && s1 != null) ecSub = s1.ToString();
                                else if (emp.TryGetValue("EmployeeCode", out var s2) && s2 != null) ecSub = s2.ToString();
                                else if (emp.TryGetValue("Ecode", out var s3) && s3 != null) ecSub = s3.ToString();

                                if (!string.IsNullOrEmpty(ecSub) && subDeptMap.TryGetValue(ecSub, out var sd))
                                {
                                    emp["subDepartment1"] = sd.n1;
                                    emp["subDepartment2"] = sd.n2;
                                    emp["subDepartment3"] = sd.n3;
                                }
                                else
                                {
                                    emp["subDepartment1"] = null;
                                    emp["subDepartment2"] = null;
                                    emp["subDepartment3"] = null;
                                }
                            }

                            // Return the data with additional metadata
                            var response = new
                            {
                                Success = true,
                                Data = employees,
                                Count = employees.Count,
                                Parameters = new
                                {
                                    IsActive = isActive,
                                    AllEmployee = allEmployee,
                                    CompanyId = companyId
                                },
                                GeneratedAt = DateTime.Now
                            };

                            return Ok(response);
                        }
                    }
                }
            }
            catch (SqlException ex)
            {
                return StatusCode(500, new
                {
                    Success = false,
                    Message = "Database error occurred",
                    Error = ex.Message
                });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new
                {
                    Success = false,
                    Message = "An error occurred while fetching employee data",
                    Error = ex.Message
                });
            }
        }

        //[HttpPost("upsertMarketingEmpChecklist")]
        //public async Task<IActionResult> upsertMarketingEmpChecklist([FromBody] MarketingEmpChecklistDto EmpDto)
        //{
        //    try
        //    {
        //        if (!ModelState.IsValid)
        //        {
        //            return BadRequest(ModelState);
        //        }

        //        var result = await _uow.upsertMarketingEmpChecklistAsync(EmpDto);

        //        return StatusCode((int)result.Code, new
        //        {
        //            Status = result.Status,
        //            Message = result.Message
        //        });
        //    }
        //    catch (Exception ex)
        //    {
        //        // Console log instead of _logger (since logger not injected)
        //        Console.WriteLine($"Error in UpsertPFApprovel: {ex.Message}");

        //        return StatusCode(StatusCodes.Status500InternalServerError, new
        //        {
        //            Status = false,
        //            Message = "An error occurred while processing PF approval request"
        //        });
        //    }
        //}

        //[Authorize]
        //[HttpGet("GetEmployeeResignationChecklistMaster")]
        //public async Task<IActionResult> GetEmployeeResignationChecklistMaster()
        //{
        //    try
        //    {
        //        var employees = await _uow.GetEmployeeResignationChecklistMasterAsync();
        //        return Ok(new {Data = employees });
        //    }
        //    catch(Exception ex)
        //    {
        //        return StatusCode(StatusCodes.Status500InternalServerError, ex.Message);
        //    }
        //}

        //[Authorize]
        [HttpGet("GetEmployeeResignationChecklist")]
        public async Task<IActionResult> GetEmployeeResignationChecklist(string ECode)
        {
            try
            {
                var employees = await _uow.GetEmployeeResignationChecklistByECodeAsync(ECode);
                //return Ok(new { Data = employees });
                return Ok(new
                {
                    Status = true,
                    Message = "Resignation list successfully retrieved",
                    Data = employees
                });
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Error fetching Company");
                return StatusCode(StatusCodes.Status500InternalServerError, new
                {
                    Status = false,
                    Message = "An error occurred while fetching departments",
                    Error = ex.Message
                });
            }
        }

        [HttpPost("SaveChecklistResponse")]
        public async Task<IActionResult> SaveChecklistResponse([FromForm] ResignationChecklistResponseListDto dto)
        {
            try
            {
                var identity = HttpContext.User.Identity as ClaimsIdentity;
                var userClaims = AuthenticUserDetails.GetCurrentUserDetails(identity);
                

                if (userClaims == null || string.IsNullOrEmpty(userClaims.EmployeeId))
                {
                    return BadRequest(new
                    {
                        Status = false,
                        Message = "Invalid user credentials."
                    });
                }
                if (!ModelState.IsValid)
                    return BadRequest(ModelState);

                // Parse JSON items
                List<ResignationChecklistItemDto> items;
                try
                {
                    items = System.Text.Json.JsonSerializer.Deserialize<List<ResignationChecklistItemDto>>(dto.ItemsJson) 
                        ?? new List<ResignationChecklistItemDto>();
                }
                catch
                {
                    return BadRequest(new
                    {
                        Status = false,
                        Message = "Invalid ItemsJson format."
                    });
                }

                // Get files from form - they can be named as "Attachment", "Attachment[0]", "Attachment[1]", etc.
                // Extract index from name if present, otherwise use order
                var attachmentFiles = Request.Form.Files
                    .Where(f => f.Name.StartsWith("Attachment", StringComparison.OrdinalIgnoreCase))
                    .OrderBy(f => 
                    {
                        // Try to extract index from name like "Attachment[0]" or "Attachment0"
                        var name = f.Name;
                        if (name.Contains('[') && name.Contains(']'))
                        {
                            var start = name.IndexOf('[') + 1;
                            var end = name.IndexOf(']');
                            if (int.TryParse(name.Substring(start, end - start), out int index))
                                return index;
                        }
                        else if (name.Length > "Attachment".Length)
                        {
                            var suffix = name.Substring("Attachment".Length);
                            if (int.TryParse(suffix, out int index))
                                return index;
                        }
                        return int.MaxValue; // Put files without index at the end
                    })
                    .ToList();

                var result = await _uow.SaveChecklistListAsync(items, attachmentFiles, userClaims.EmployeeId);

                return Ok(new
                {
                    Status = true,
                    Message = "Resignation checklist responses successfully saved",
                    Data = result
                });
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Error saving checklist responses");
                return StatusCode(StatusCodes.Status500InternalServerError, new
                {
                    Status = false,
                    Message = "An error occurred while saving checklist responses",
                    Error = ex.Message
                });
            }
        }

        [HttpPost("CheckEcodeExists")]
        public async Task<IActionResult> CheckEcodeExists([FromForm] string ecode)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(ecode))
                {
                    return BadRequest(new { message = "Ecode is required." });
                }

                using (var connection = _context.Database.GetDbConnection())
                {
                    await connection.OpenAsync();
                    using (var command = connection.CreateCommand())
                    {
                        command.CommandText = "SELECT Ecode FROM tblEmployee WHERE Ecode = @Ecode";
                        command.Parameters.Add(new SqlParameter("@Ecode", SqlDbType.NVarChar) { Value = ecode });

                        var result = await command.ExecuteScalarAsync();

                        if (result != null)
                        {
                            return Ok(new { exists = true, message = "Ecode already exists" });
                        }
                        else
                        {
                            return Ok(new { exists = false, message = "Ecode does not exist" });
                        }
                    }
                }
            }
            catch (SqlException ex)
            {
                return StatusCode(500, new { message = "Database error occurred.", error = ex.Message });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { message = "An unexpected error occurred.", error = ex.Message });
            }
        }
    }
}
