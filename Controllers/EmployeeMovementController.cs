using HRMSAPI.DTO;
using HRMSAPI.Extension;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Security.Claims;
using System.Text.Json;
using System.Threading.Tasks;

namespace HRMSAPI.Controllers
{
    /// <summary>
    /// Employee Movement (BRD: Employee_Movement_BRD.docx, 12-Oct-2026). One request per employee
    /// per movement covers any mix of Location / Department (+SD1-SD3) / Reporting Manager /
    /// Designation changes. Approval steps are built from tblEmployeeMovementStepConfig (the
    /// approval matrix -- edit rows, no code change): Current RM release -> New RM acceptance ->
    /// HRBP validation (BGT seat check) -> HR Head final -> HR Ops "Apply", which writes the
    /// To-values to tblEmployee. tblEmployee is system-versioned, so every applied movement shows
    /// up in the existing Employee Change Log (BRD rule 4).
    ///
    /// Self-contained ADO.NET (no DbContext changes), same shape as OfficialVisitController.
    /// Writes only to the three tblEmployeeMovement* tables, plus the single tblEmployee UPDATE in
    /// the Apply step. No DELETE / TRUNCATE / DROP anywhere.
    /// Tables: DatabaseScripts/Create_EmployeeMovement_20261013.sql;
    /// menu: DatabaseScripts/Add_EmployeeMovement_Menu_20261013.sql.
    /// </summary>
    [ApiController]
    [Route("api/[controller]")]
    [Authorize]
    [RequirePageAccess(PageRoute)]
    public class EmployeeMovementController : ControllerBase
    {
        private const string PageRoute = "/employees/employee-movement";

        private readonly IConfiguration _config;
        public EmployeeMovementController(IConfiguration config) { _config = config; }

        private static class RequestStatus
        {
            public const int Approved = 1;   // final approval done, awaiting Apply
            public const int Rejected = 2;
            public const int Pending = 4;
            public const int Completed = 6;
            public const int Cancelled = 7;
        }

        private static class StepStatus
        {
            public const int Waiting = 0;
            public const int Approved = 1;
            public const int Rejected = 2;
            public const int Pending = 4;
            public const int Skipped = 9;
        }

        private static class TransferTypes
        {
            public const string Permanent = "PERMANENT";
            public const string Temporary = "TEMPORARY";
        }

        // RBAC (19-Nov): only IT Superadmin has every right on this page; Master / SuperAdmin are
        // treated like any other role here.
        private static readonly string[] AdminRoles = { "itsuperadmin" };
        private static readonly string[] SeeAllRoles = { "hr", "hrhead" };

        private SqlConnection Open()
        {
            var c = new SqlConnection(_config.GetConnectionString("DefaultConnection"));
            c.Open();
            return c;
        }

        // ---------------------------------------------------------------- caller

        // Rights on this page, assigned per role by IT Superadmin in the RBAC panel: Actions under
        // the "Employee Movement" sub-module (ActionMaster, ticks in RBACNode). Seeded by
        // DatabaseScripts/Add_EmployeeMovement_RbacActions_20261119.sql.
        private static class Rights
        {
            public const string ViewAll = "View All Requests";       // All Requests tab, any history, Department HOD
            public const string ApproveAll = "Approve Any Step";     // approve / reject whatever step is pending
            public const string RaiseAny = "Raise For Anyone";       // raise for any employee
            public const string OwnOnly = "Own Requests Only";       // raise / see only their own requests
            public const string Report = "Movement Report";          // date-range report download
        }

        private sealed class Caller
        {
            public long EmployeeId;
            public string Ecode = string.Empty;
            public string Name = string.Empty;
            public HashSet<string> Roles = new();
            public HashSet<string> Granted = new(StringComparer.OrdinalIgnoreCase);
            public bool IsAdmin => Roles.Overlaps(AdminRoles);   // IT Superadmin: every right
            bool Has(string right) => IsAdmin || Granted.Contains(right);
            public bool CanSeeAll => Has(Rights.ViewAll);
            public bool CanApproveAll => Has(Rights.ApproveAll);
            public bool CanRaiseAny => Has(Rights.RaiseAny);
            public bool CanReport => Has(Rights.Report);
            public bool OwnOnly => !IsAdmin && Granted.Contains(Rights.OwnOnly) && !CanSeeAll && !CanRaiseAny;
            public bool IsSelf(string? ecode) =>
                Ecode.Length > 0 && string.Equals(Ecode, (ecode ?? string.Empty).Trim(), StringComparison.OrdinalIgnoreCase);
        }

        // "HR-HEAD", "HR Head", "IT Superadmin" -> "hrhead", "hrhead", "itsuperadmin"
        private static string NormRole(string? r) =>
            (r ?? string.Empty).Replace(" ", string.Empty).Replace("-", string.Empty).Replace("_", string.Empty).ToLowerInvariant();

        private Caller GetCaller(SqlConnection conn)
        {
            var identity = HttpContext.User.Identity as ClaimsIdentity;
            var uc = AuthenticUserDetails.GetCurrentUserDetails(identity);
            long.TryParse(uc?.EmployeeId, out var employeeId);
            var caller = new Caller { EmployeeId = employeeId };
            if (!string.IsNullOrWhiteSpace(uc?.role)) caller.Roles.Add(NormRole(uc.role));

            var emp = Query(conn, null, "SELECT TOP 1 Ecode, [FULL NAME] AS FullName FROM dbo.tblEmployee WHERE EmployeeId = @Id",
                P("@Id", employeeId)).FirstOrDefault();
            if (emp != null)
            {
                caller.Ecode = (emp["Ecode"] as string ?? string.Empty).Trim();
                caller.Name = (emp["FullName"] as string ?? string.Empty).Trim();
            }
            foreach (var row in Query(conn, null,
                "SELECT r.RoleName FROM dbo.tblEmployeeRole er JOIN dbo.tblRole r ON r.RoleId = er.RoleId WHERE er.EmployeeId = @Id",
                P("@Id", employeeId)))
                caller.Roles.Add(NormRole(row["RoleName"] as string));

            // Rights ticked in the RBAC panel for any of the caller's roles.
            bool configured = false;
            foreach (var row in Query(conn, null, @"
SELECT a.ActionName,
       CASE WHEN EXISTS (SELECT 1 FROM dbo.tblEmployeeRole er
                         JOIN dbo.tblRole r ON r.RoleId = er.RoleId
                         JOIN dbo.RBACNode n ON n.RoleId = r.RoleId AND n.NodeType = 'Action' AND n.RefId = a.Id AND n.IsChecked = 1
                         WHERE er.EmployeeId = @Id) THEN 1 ELSE 0 END AS Granted
FROM dbo.ActionMaster a
WHERE a.SubModuleId = (SELECT TOP 1 m.SubModuleId FROM dbo.tblPageRouteMap m WHERE m.RoutePath = @Route)
  AND ISNULL(a.IsActive, 1) = 1 AND ISNULL(a.IsDeleted, 0) = 0",
                P("@Id", employeeId), P("@Route", PageRoute)))
            {
                configured = true;
                if (Convert.ToInt32(row["Granted"]) == 1) caller.Granted.Add(row["ActionName"] as string ?? string.Empty);
            }

            // Before the actions exist in the RBAC panel: HR / HR Head get all, plain Employee own only.
            if (!configured)
            {
                if (caller.Roles.Overlaps(SeeAllRoles))
                    caller.Granted.UnionWith(new[] { Rights.ViewAll, Rights.ApproveAll, Rights.RaiseAny });
                else if (caller.Roles.Count > 0 && caller.Roles.All(r => r == "employee"))
                    caller.Granted.Add(Rights.OwnOnly);
            }
            return caller;
        }

        private string ClientIp() => HttpContext.Connection.RemoteIpAddress?.ToString() ?? string.Empty;

        // ---------------------------------------------------------------- endpoints

        // GET api/EmployeeMovement/Me -- what the caller may do on this page (drives the tabs).
        [HttpGet("Me")]
        public IActionResult Me()
        {
            using var conn = Open();
            var caller = GetCaller(conn);
            return Ok(new { status = true, data = new {
                ecode = caller.Ecode, name = caller.Name, isAdmin = caller.IsAdmin,
                canSeeAll = caller.CanSeeAll, canApproveAll = caller.CanApproveAll, canRaiseAny = caller.CanRaiseAny,
                canReport = caller.CanReport, ownOnly = caller.OwnOnly } });
        }

        // GET api/EmployeeMovement/Report?from=2026-11-01&to=2026-11-30&dateType=raised|effective
        // Every request in the range with its full approval trail (for the Excel download).
        // IT Superadmin, or a role given "Movement Report" in the RBAC panel.
        [HttpGet("Report")]
        public IActionResult Report([FromQuery] DateTime from, [FromQuery] DateTime to, [FromQuery] string dateType = "raised")
        {
            if (from == default || to == default) return BadRequest(new { status = false, message = "From and To dates are required." });
            if (to.Date < from.Date) return BadRequest(new { status = false, message = "To date cannot be before From date." });
            using var conn = Open();
            var caller = GetCaller(conn);
            if (!caller.CanReport) return StatusCode(403, new { status = false, message = "You do not have the Movement Report right." });

            string col = string.Equals(dateType, "effective", StringComparison.OrdinalIgnoreCase) ? "r.EffectiveDate" : "r.CreatedOn";
            var p = new[] { P("@F", from.Date), P("@T", to.Date.AddDays(1)) };
            // + the employee's CURRENT master details (as on the report date) next to the request's From/To.
            var requests = Query(conn, null, RequestSelect.Replace("SELECT r.*,", "SELECT r.*, cur.*,") + $@"
OUTER APPLY (SELECT TOP 1 ce.MOBILE AS CurMobile, ce.[EMAIL ADDRESS] AS CurEmail, ce.GENDER AS CurGender, ce.DOB AS CurDob,
                    ce.DOJ AS CurDoj, ce.IsActive AS CurIsActive, ce.DateOfLeft AS CurDateOfLeft,
                    co.CompanyName AS CurCompany, cl.STCode AS CurStCode, cl.LocationName AS CurLocationName,
                    cst.StateName AS CurState, crg.RegionName AS CurRegion, czn.ZoneName AS CurZone,
                    cd.DepartmentName AS CurDepartmentName,
                    cs1.SubDepartmentName AS CurSubDepartment1Name, cs2.SubDepartmentName AS CurSubDepartment2Name,
                    cs3.SubDepartmentName AS CurSubDepartment3Name,
                    cg.DesignationName AS CurDesignationName,
                    ce.ReportHeadEcode AS CurReportHeadEcode, crm.[FULL NAME] AS CurReportHeadName,
                    crmg.DesignationName AS CurReportHeadDesignation
             FROM dbo.tblEmployee ce
             LEFT JOIN dbo.tblCompany co        ON co.CompanyId = ce.CompanyId
             LEFT JOIN dbo.tblLocation cl       ON cl.LocationId = ce.LocationId
             LEFT JOIN dbo.tblState cst         ON cst.StateId = cl.StateId
             LEFT JOIN dbo.tblRegion crg        ON crg.RegionId = cl.RegionId
             LEFT JOIN dbo.tblZone czn          ON czn.Id = cl.ZoneId
             LEFT JOIN dbo.tblDepartment cd     ON cd.DepartmentId = ce.DepartmentId
             LEFT JOIN dbo.tblSubDepartment cs1 ON cs1.SubDepartmentId = ce.SubDepartmentId1
             LEFT JOIN dbo.tblSubDepartment cs2 ON cs2.SubDepartmentId = ce.SubDepartmentId2
             LEFT JOIN dbo.tblSubDepartment cs3 ON cs3.SubDepartmentId = ce.SubDepartmentId3
             LEFT JOIN dbo.tblDesignation cg    ON cg.DesignationId = ce.DesignationId
             LEFT JOIN dbo.tblEmployee crm      ON crm.Ecode = LTRIM(RTRIM(ce.ReportHeadEcode))
             LEFT JOIN dbo.tblDesignation crmg  ON crmg.DesignationId = crm.DesignationId
             WHERE ce.EmployeeId = r.EmployeeId) cur
WHERE {col} >= @F AND {col} < @T ORDER BY r.Id", p);
            var steps = Query(conn, null, $@"
SELECT s.RequestId, s.StepNo, s.StepCode, s.StepName, s.ApproverEcode, a.FullName AS ApproverName,
       s.StatusId, s.ActionBy, s.ActionByName, s.ActionOn, s.Remarks
FROM dbo.tblEmployeeMovementStep s
JOIN dbo.tblEmployeeMovementRequest r ON r.Id = s.RequestId
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName FROM dbo.tblEmployee x WHERE x.Ecode = s.ApproverEcode ORDER BY x.IsActive DESC) a
WHERE {col} >= @F AND {col} < @T
ORDER BY s.RequestId, s.StepNo", P("@F", from.Date), P("@T", to.Date.AddDays(1)));
            // Current reporting chain of each employee in the report: level 1 = RM, 2 = RM's RM, ... up to
            // the top (max 15 levels; also stops on a self-reporting top or a loop).
            var hierarchy = Query(conn, null, $@"
WITH emp AS (
    SELECT DISTINCT r.EmployeeId, e.ReportHeadEcode
    FROM dbo.tblEmployeeMovementRequest r
    JOIN dbo.tblEmployee e ON e.EmployeeId = r.EmployeeId
    WHERE {col} >= @F AND {col} < @T AND ISNULL(LTRIM(RTRIM(e.ReportHeadEcode)), '') <> ''
), chain AS (
    SELECT emp.EmployeeId, 1 AS Lvl, m.Ecode, m.[FULL NAME] AS FullName, m.DesignationId, m.DepartmentId, m.LocationId,
           m.IsActive, m.ReportHeadEcode, CAST('|' + m.Ecode + '|' AS varchar(400)) AS Path
    FROM emp JOIN dbo.tblEmployee m ON m.Ecode = LTRIM(RTRIM(emp.ReportHeadEcode))
    UNION ALL
    SELECT c.EmployeeId, c.Lvl + 1, m.Ecode, m.[FULL NAME], m.DesignationId, m.DepartmentId, m.LocationId,
           m.IsActive, m.ReportHeadEcode, CAST(c.Path + m.Ecode + '|' AS varchar(400))
    FROM chain c JOIN dbo.tblEmployee m ON m.Ecode = LTRIM(RTRIM(c.ReportHeadEcode))
    WHERE c.Lvl < 15 AND c.Path NOT LIKE '%|' + m.Ecode + '|%'
)
SELECT c.EmployeeId, c.Lvl, c.Ecode, c.FullName, g.DesignationName, d.DepartmentName, l.STCode, l.LocationName, c.IsActive
FROM chain c
LEFT JOIN dbo.tblDesignation g ON g.DesignationId = c.DesignationId
LEFT JOIN dbo.tblDepartment d  ON d.DepartmentId = c.DepartmentId
LEFT JOIN dbo.tblLocation l    ON l.LocationId = c.LocationId
ORDER BY c.EmployeeId, c.Lvl
OPTION (MAXRECURSION 20)", P("@F", from.Date), P("@T", to.Date.AddDays(1)));
            return Ok(new { status = true, data = new { requests, steps, hierarchy } });
        }

        // GET api/EmployeeMovement/Preview?ecode=V41797
        // Current org fields of the employee + any open movement request.
        [HttpGet("Preview")]
        public IActionResult Preview([FromQuery] string ecode)
        {
            if (string.IsNullOrWhiteSpace(ecode)) return BadRequest(new { status = false, message = "E-code is required." });
            using var conn = Open();
            var caller = GetCaller(conn);
            if (caller.OwnOnly && !caller.IsSelf(ecode))
                return StatusCode(403, new { status = false, message = "You can raise a movement request for yourself only." });
            var emp = LoadEmployee(conn, null, ecode.Trim());
            if (emp == null) return NotFound(new { status = false, message = "Employee not found." });

            var open = Query(conn, null,
                "SELECT TOP 1 Id, RequestNo, StatusId FROM dbo.tblEmployeeMovementRequest WHERE EmployeeId = @E AND StatusId IN (1, 4) ORDER BY Id DESC",
                P("@E", emp["EmployeeId"])).FirstOrDefault();

            // Who would approve, from the current store / department (shown on the raise form).
            int? loc = AsInt(emp["LocationId"]), dept = AsInt(emp["DepartmentId"]);
            bool ho = IsHeadOffice(conn, null, loc);
            var head = ho ? DepartmentHod(conn, null, dept) : StoreClusterManager(conn, null, loc);
            var desig = ho ? ((emp["ReportHeadEcode"] as string)?.Trim(), (string?)(string.IsNullOrWhiteSpace(emp["ReportHeadEcode"] as string) ? "Employee has no reporting manager." : null))
                           : StoreZonalManager(conn, null, loc);
            var hierarchy = new
            {
                isHeadOffice = ho,
                releasingHead = head.ecode, releasingHeadName = EmployeeName(conn, null, head.ecode), releasingHeadError = head.error,
                designationHead = desig.Item1, designationHeadName = EmployeeName(conn, null, desig.Item1), designationHeadError = desig.Item2,
            };
            return Ok(new { status = true, data = new { employee = emp, openRequest = open, hierarchy } });
        }

        // GET api/EmployeeMovement/LocationHead?locationId=12&departmentId=5
        // Receiving approver for a target: CM of the store, or the department HOD for Head Office.
        [HttpGet("LocationHead")]
        public IActionResult LocationHead([FromQuery] int locationId, [FromQuery] int? departmentId)
        {
            using var conn = Open();
            bool ho = IsHeadOffice(conn, null, locationId);
            var head = ho ? DepartmentHod(conn, null, departmentId) : StoreClusterManager(conn, null, locationId);
            return Ok(new { status = true, data = new { isHeadOffice = ho, ecode = head.ecode, name = EmployeeName(conn, null, head.ecode), error = head.error } });
        }

        // GET api/EmployeeMovement/DepartmentHod -- every active department with its HOD (Head Office approvals).
        // The HR department can also have HOD 2 / HOD 3 (allowsMultipleHods); any one of them approves.
        [HttpGet("DepartmentHod")]
        public IActionResult GetDepartmentHods()
        {
            using var conn = Open();
            var rows = Query(conn, null, @"
SELECT d.DepartmentId, d.DepartmentName, h.HODEcode, e.[FULL NAME] AS HODName, e.IsActive AS HODActive, h.UpdatedOn, h.CreatedOn
FROM dbo.tblDepartment d
LEFT JOIN dbo.tblDepartmentHOD h ON h.DepartmentId = d.DepartmentId AND h.IsActive = 1
OUTER APPLY (SELECT TOP 1 x.[FULL NAME], x.IsActive FROM dbo.tblEmployee x WHERE x.Ecode = h.HODEcode ORDER BY x.IsActive DESC) e
WHERE ISNULL(d.isActive, 1) = 1 AND ISNULL(d.isDeleted, 0) = 0
ORDER BY d.DepartmentName");
            bool extraTable = HasAdditionalHodTable(conn, null);
            var extras = extraTable
                ? Query(conn, null, @"
SELECT a.DepartmentId, a.Slot, a.HODEcode, e.[FULL NAME] AS HODName, e.IsActive AS HODActive
FROM dbo.tblDepartmentHODAdditional a
OUTER APPLY (SELECT TOP 1 x.[FULL NAME], x.IsActive FROM dbo.tblEmployee x WHERE x.Ecode = a.HODEcode ORDER BY x.IsActive DESC) e
WHERE a.IsActive = 1")
                : new List<Dictionary<string, object?>>();
            foreach (var r in rows)
            {
                bool multi = extraTable && IsMultiHodDepartment(r["DepartmentName"] as string);
                r["allowsMultipleHods"] = multi;
                foreach (int slot in new[] { 2, 3 })
                {
                    var x = extras.FirstOrDefault(e => Convert.ToInt32(e["DepartmentId"]) == Convert.ToInt32(r["DepartmentId"]) && Convert.ToInt32(e["Slot"]) == slot);
                    r[$"HOD{slot}Ecode"] = x?["HODEcode"];
                    r[$"HOD{slot}Name"] = x?["HODName"];
                    r[$"HOD{slot}Active"] = x?["HODActive"];
                }
            }
            return Ok(new { status = true, data = rows });
        }

        // POST api/EmployeeMovement/DepartmentHod { departmentId, hodEcode, slot } -- set / change a HOD
        // (empty hodEcode = clear). Slot 1 (default) = HOD 1; slot 2 / 3 = extra HODs, HR department only.
        // HR / HR Head / admin. Updates in place; nothing is deleted.
        [HttpPost("DepartmentHod")]
        public IActionResult SetDepartmentHod([FromBody] EmployeeMovementDeptHodDto dto)
        {
            if (dto == null || dto.DepartmentId <= 0) return BadRequest(new { status = false, message = "Department is required." });
            int slot = dto.Slot ?? 1;
            if (slot < 1 || slot > MaxHods) return BadRequest(new { status = false, message = $"HOD slot must be 1 to {MaxHods}." });
            using var conn = Open();
            var caller = GetCaller(conn);
            if (!caller.CanSeeAll) return StatusCode(403, new { status = false, message = "Only HR / HR Head / admin can set department HODs." });

            string table = "dbo.tblDepartmentHOD", slotFilter = string.Empty;
            if (slot > 1)
            {
                string? deptName = Scalar(conn, null, "SELECT TOP 1 DepartmentName FROM dbo.tblDepartment WHERE DepartmentId = @D", P("@D", dto.DepartmentId)) as string;
                if (!IsMultiHodDepartment(deptName))
                    return BadRequest(new { status = false, message = "Only the HR department can have more than one HOD." });
                if (!HasAdditionalHodTable(conn, null))
                    return BadRequest(new { status = false, message = "HOD 2 / HOD 3 are not available yet -- run Create_tblDepartmentHODAdditional_20261123.sql first." });
                table = "dbo.tblDepartmentHODAdditional";
                slotFilter = " AND Slot = @Slot";
            }

            string by = caller.EmployeeId.ToString();
            string ecode = (dto.HodEcode ?? string.Empty).Trim().ToUpperInvariant();
            if (ecode.Length == 0)
            {
                Exec(conn, null, $"UPDATE {table} SET IsActive = 0, UpdatedOn = GETDATE(), UpdatedBy = @By WHERE DepartmentId = @D AND IsActive = 1{slotFilter}",
                    P("@By", by), P("@D", dto.DepartmentId), P("@Slot", slot));
                return Ok(new { status = true, message = $"HOD {slot} cleared." });
            }
            var hod = Query(conn, null, "SELECT TOP 1 IsActive, IsDeleted, DateOfLeft FROM dbo.tblEmployee WHERE Ecode = @E ORDER BY IsActive DESC, EmployeeId DESC", P("@E", ecode)).FirstOrDefault();
            if (hod == null || !IsActiveEmployee(hod)) return BadRequest(new { status = false, message = $"{ecode} is not an active employee." });
            if (DepartmentHodEcodes(conn, null, dto.DepartmentId).Where(x => x.slot != slot).Any(x => string.Equals(x.ecode, ecode, StringComparison.OrdinalIgnoreCase)))
                return BadRequest(new { status = false, message = $"{ecode} is already a HOD of this department." });

            int n = Exec(conn, null, $"UPDATE {table} SET HODEcode = @H, UpdatedOn = GETDATE(), UpdatedBy = @By WHERE DepartmentId = @D AND IsActive = 1{slotFilter}",
                P("@H", ecode), P("@By", by), P("@D", dto.DepartmentId), P("@Slot", slot));
            if (n == 0)
            {
                if (slot == 1)
                    Exec(conn, null, "INSERT INTO dbo.tblDepartmentHOD (DepartmentId, HODEcode, IsActive, CreatedOn, CreatedBy) VALUES (@D, @H, 1, GETDATE(), @By)",
                        P("@D", dto.DepartmentId), P("@H", ecode), P("@By", by));
                else
                    Exec(conn, null, "INSERT INTO dbo.tblDepartmentHODAdditional (DepartmentId, Slot, HODEcode, IsActive, CreatedOn, CreatedBy) VALUES (@D, @Slot, @H, 1, GETDATE(), @By)",
                        P("@D", dto.DepartmentId), P("@Slot", slot), P("@H", ecode), P("@By", by));
            }
            return Ok(new { status = true, message = $"HOD {slot} set to {ecode}." });
        }

        // POST api/EmployeeMovement/SeatCheck -- BGT seat availability at a target store+dept+designation.
        [HttpPost("SeatCheck")]
        public IActionResult SeatCheck([FromBody] EmployeeMovementSeatCheckDto dto)
        {
            if (dto == null || dto.LocationId <= 0 || dto.DepartmentId <= 0 || dto.DesignationId <= 0)
                return BadRequest(new { status = false, message = "Location, department and designation are required." });
            using var conn = Open();
            var seat = RunSeatCheck(conn, null, dto.LocationId, dto.DepartmentId, dto.SubDepartmentId1, dto.SubDepartmentId2, dto.SubDepartmentId3, dto.DesignationId);
            return Ok(new { status = true, data = seat });
        }

        // POST api/EmployeeMovement/Create
        [HttpPost("Create")]
        public IActionResult Create([FromBody] EmployeeMovementCreateDto dto)
        {
            if (dto == null || string.IsNullOrWhiteSpace(dto.Ecode))
                return BadRequest(new { status = false, message = "E-code is required." });
            if (string.IsNullOrWhiteSpace(dto.Reason))
                return BadRequest(new { status = false, message = "Reason is required." });
            if (dto.EffectiveDate.Date < DateTime.Today)
                return BadRequest(new { status = false, message = "Effective date cannot be in the past." });

            using var conn = Open();
            var caller = GetCaller(conn);

            var emp = LoadEmployee(conn, null, dto.Ecode.Trim());
            if (emp == null) return BadRequest(new { status = false, message = "Employee not found." });
            if (!IsActiveEmployee(emp)) return BadRequest(new { status = false, message = "Employee is not active." });

            long employeeId = Convert.ToInt64(emp["EmployeeId"]);
            string empEcode = (emp["Ecode"] as string ?? string.Empty).Trim();

            int? curLoc = AsInt(emp["LocationId"]), curDept = AsInt(emp["DepartmentId"]), curDesg = AsInt(emp["DesignationId"]);
            int? curSd1 = AsInt(emp["SubDepartmentId1"]), curSd2 = AsInt(emp["SubDepartmentId2"]), curSd3 = AsInt(emp["SubDepartmentId3"]);
            string curRm = (emp["ReportHeadEcode"] as string ?? string.Empty).Trim();

            // HR sheet, 1st level: raised by the direct reporting manager or the HOD (store: Cluster
            // Manager of the store; Head Office: HOD of the department). Admins may always raise.
            // Checked first, so someone who may not raise learns nothing else about the employee.
            // RBAC (19-Nov): HR / HR Head raise for anyone; everyone may raise their own; the plain
            // Employee role raises only their own.
            bool curIsHo = IsHeadOffice(conn, null, curLoc);
            var curHead = curIsHo ? DepartmentHod(conn, null, curDept) : StoreClusterManager(conn, null, curLoc);
            if (caller.OwnOnly && !caller.IsSelf(empEcode))
                return StatusCode(403, new { status = false, message = "You can raise a movement request for yourself only." });
            bool mayRaise = caller.CanRaiseAny || caller.IsSelf(empEcode)
                || (curRm.Length > 0 && string.Equals(caller.Ecode, curRm, StringComparison.OrdinalIgnoreCase))
                || (curHead.ecode != null && string.Equals(caller.Ecode, curHead.ecode, StringComparison.OrdinalIgnoreCase));
            if (!mayRaise)
                return StatusCode(403, new { status = false, message = $"Only {empEcode}'s reporting manager{(curRm.Length > 0 ? $" ({curRm})" : "")} or {(curIsHo ? "department HOD" : "the store's Cluster Manager")}{(curHead.ecode != null ? $" ({curHead.ecode})" : "")} can raise this request." });

            // BRD rule 1: one open request per employee -- every change goes into that one request.
            var open = Query(conn, null,
                "SELECT TOP 1 RequestNo FROM dbo.tblEmployeeMovementRequest WHERE EmployeeId = @E AND StatusId IN (1, 4)",
                P("@E", employeeId)).FirstOrDefault();
            if (open != null)
                return BadRequest(new { status = false, message = $"Employee already has an open movement request ({open["RequestNo"]}). Raise one request covering all changes." });

            bool isLoc = dto.ToLocationId.HasValue && dto.ToLocationId != curLoc;
            bool isDept = dto.ToDepartmentId.HasValue &&
                          (dto.ToDepartmentId != curDept || dto.ToSubDepartmentId1 != curSd1 || dto.ToSubDepartmentId2 != curSd2 || dto.ToSubDepartmentId3 != curSd3);
            string newRm = (dto.ToReportHeadEcode ?? string.Empty).Trim().ToUpperInvariant();
            bool isRm = newRm.Length > 0 && !string.Equals(newRm, curRm, StringComparison.OrdinalIgnoreCase);
            bool isDesg = dto.ToDesignationId.HasValue && dto.ToDesignationId != curDesg;

            if (!isLoc && !isDept && !isRm && !isDesg)
                return BadRequest(new { status = false, message = "Nothing changes -- the new values are the same as the current ones." });

            // HR sheet: a designation change does not carry a location transfer.
            if (isLoc && isDesg)
                return BadRequest(new { status = false, message = "A designation change can't include a location transfer -- raise them as separate requests." });

            // Location change: PERMANENT moves the home store; TEMPORARY posts the employee to
            // another store from EffectiveDate to TempToDate and keeps the home store (and seat).
            string? transferType = null;
            DateTime? tempToDate = null;
            if (isLoc)
            {
                transferType = string.IsNullOrWhiteSpace(dto.LocationTransferType) ? TransferTypes.Permanent : dto.LocationTransferType.Trim().ToUpperInvariant();
                if (transferType != TransferTypes.Permanent && transferType != TransferTypes.Temporary)
                    return BadRequest(new { status = false, message = "Location transfer type must be Permanent or Temporary." });
                if (transferType == TransferTypes.Temporary)
                {
                    if (!dto.TempToDate.HasValue)
                        return BadRequest(new { status = false, message = "Temporary transfer needs a 'till' date." });
                    if (dto.TempToDate.Value.Date < dto.EffectiveDate.Date)
                        return BadRequest(new { status = false, message = "Temporary transfer 'till' date cannot be before the effective date." });
                    tempToDate = dto.TempToDate.Value.Date;
                }
            }
            bool isTempLoc = transferType == TransferTypes.Temporary;

            // --- master data checks
            if (isLoc)
            {
                var loc = Query(conn, null, "SELECT TOP 1 LocationId FROM dbo.tblLocation WHERE LocationId = @L AND ISNULL(IsActive, 1) = 1 AND ISNULL(IsDeleted, 0) = 0",
                    P("@L", dto.ToLocationId)).FirstOrDefault();
                if (loc == null) return BadRequest(new { status = false, message = "Selected location is not active." });
            }
            if (isDept)
            {
                var d = Query(conn, null, "SELECT TOP 1 DepartmentName FROM dbo.tblDepartment WHERE DepartmentId = @D AND ISNULL(isActive, 1) = 1 AND ISNULL(isDeleted, 0) = 0",
                    P("@D", dto.ToDepartmentId)).FirstOrDefault();
                if (d == null) return BadRequest(new { status = false, message = "Selected department is inactive." });
            }
            if (isDesg)
            {
                var g = Query(conn, null, "SELECT TOP 1 DesignationName FROM dbo.tblDesignation WHERE DesignationId = @G AND ISNULL(isActive, 1) = 1 AND ISNULL(isDeleted, 0) = 0",
                    P("@G", dto.ToDesignationId)).FirstOrDefault();
                if (g == null) return BadRequest(new { status = false, message = "Selected designation is inactive." });
            }
            if (isRm)
            {
                var rmErr = ValidateNewRm(conn, null, empEcode, newRm);
                if (rmErr != null) return BadRequest(new { status = false, message = rmErr });
            }

            // --- BGT seat check (BRD rule 2), every movement type. Enforced at HR Head approval;
            // here it is only a heads-up for whoever raises the request.
            int tLoc = (isLoc && !isTempLoc ? dto.ToLocationId : curLoc) ?? 0;   // temporary posting keeps the home seat
            int tDept = (isDept ? dto.ToDepartmentId : curDept) ?? 0;
            int tDesg = (isDesg ? dto.ToDesignationId : curDesg) ?? 0;
            var warnings = new List<string>();
            string? seatJson = null;
            bool tempOnly = isLoc && isTempLoc && !isDept && !isDesg && !isRm;   // HR sheet: no BGT check for a temporary transfer
            if (!tempOnly)
            {
                var (seat, seatOk, seatMsg) = EvaluateSeat(conn, null, curLoc, curDept, curDesg, tLoc, tDept, tDesg,
                    isDept ? dto.ToSubDepartmentId1 : curSd1, isDept ? dto.ToSubDepartmentId2 : curSd2, isDept ? dto.ToSubDepartmentId3 : curSd3);
                seatJson = seat == null ? null : JsonSerializer.Serialize(seat);
                if (!seatOk) warnings.Add(seatMsg + " HR Head can still approve; if no seat is vacant then, the employee will go to Excess.");
            }

            // BRD rule 3: payroll-impacting changes need an effective date before the payroll cut-off.
            if (((isLoc && !isTempLoc) || isDesg) && dto.EffectiveDate.Year == DateTime.Today.Year && dto.EffectiveDate.Month == DateTime.Today.Month
                && DateTime.Today.Day >= PayrollCutoffDay)
                warnings.Add($"Payroll cut-off (day {PayrollCutoffDay}) has passed for this month -- the location state / designation change will reflect in next month's payroll.");

            // --- build steps from the approval matrix
            var flags = new HashSet<string>();
            if (isLoc) flags.Add("L");
            if (isDept) flags.Add("D");
            if (isRm) flags.Add("R");
            if (isDesg) flags.Add("G");

            var config = Query(conn, null,
                "SELECT StepNo, StepCode, StepName, ApproverType, RoleName, ApproverEcode, AppliesTo FROM dbo.tblEmployeeMovementStepConfig WHERE IsActive = 1 ORDER BY StepNo");
            var steps = new List<(int no, string code, string name, string type, string? role, string? ecode, int status, string? remarks)>();
            var usedApprovers = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            bool firstSet = false;
            foreach (var c in config)
            {
                var applies = (c["AppliesTo"] as string ?? string.Empty).Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
                if (!applies.Any(flags.Contains)) continue;

                string type = (c["ApproverType"] as string ?? "ROLE").Trim().ToUpperInvariant();
                string code = (c["StepCode"] as string ?? string.Empty).Trim();
                string? role = c["RoleName"] as string;
                string? apprEcode = null;
                int status = StepStatus.Waiting;
                string? remarks = null;

                if (type == "CURRENT_RM")
                {
                    apprEcode = curRm.Length > 0 ? curRm : null;
                    if (apprEcode == null) { status = StepStatus.Skipped; remarks = "Skipped -- employee has no current reporting manager."; }
                }
                else if (type == "NEW_RM")
                {
                    apprEcode = isRm ? newRm : null;
                    if (apprEcode == null) { status = StepStatus.Skipped; remarks = "Skipped -- reporting manager does not change."; }
                }
                else if (type == "ECODE")
                {
                    // A named approver from the matrix (e.g. a fixed HRBP / HR Head). If none is
                    // set, fall back to the step's role so the request never gets stuck.
                    apprEcode = (c["ApproverEcode"] as string ?? string.Empty).Trim().ToUpperInvariant();
                    if (apprEcode.Length == 0) { apprEcode = null; type = "ROLE"; }
                }
                else if (type == "RELEASE_HEAD")
                {
                    // Releasing location: CM of the current store, or the department HOD for Head Office.
                    if (curHead.ecode == null) return BadRequest(new { status = false, message = curHead.error });
                    apprEcode = curHead.ecode;
                }
                else if (type == "RECEIVE_HEAD")
                {
                    // Receiving location: CM of the new store, or the (new) department's HOD when moving into Head Office.
                    int? toDeptForHod = isDept ? dto.ToDepartmentId : curDept;
                    var recv = IsHeadOffice(conn, null, dto.ToLocationId) ? DepartmentHod(conn, null, toDeptForHod) : StoreClusterManager(conn, null, dto.ToLocationId);
                    if (recv.ecode == null) return BadRequest(new { status = false, message = recv.error });
                    apprEcode = recv.ecode;
                }
                else if (type == "DESIG_HEAD")
                {
                    // Designation change: Zonal Manager of the store; Head Office: the reporting manager.
                    var dh = curIsHo
                        ? (curRm.Length > 0 ? curRm : null, "Employee has no reporting manager to approve the designation change.")
                        : StoreZonalManager(conn, null, curLoc);
                    if (dh.Item1 == null) return BadRequest(new { status = false, message = dh.Item2 });
                    apprEcode = dh.Item1;
                }

                // Nobody approves the same request twice: a later step with an approver already in
                // the chain is skipped (the final HR Head step is always kept).
                if (status == StepStatus.Waiting && apprEcode != null && code != "HR_HEAD" && usedApprovers.Contains(apprEcode))
                { status = StepStatus.Skipped; remarks = $"Skipped -- {apprEcode} already approves an earlier step."; }
                if (status != StepStatus.Skipped && apprEcode != null) usedApprovers.Add(apprEcode);

                if (status == StepStatus.Waiting && !firstSet) { status = StepStatus.Pending; firstSet = true; }
                steps.Add((Convert.ToInt32(c["StepNo"]), c["StepCode"] as string ?? "", c["StepName"] as string ?? "", type, role, apprEcode, status, remarks));
            }
            if (!firstSet)
                return StatusCode(500, new { status = false, message = "No approval steps are configured (tblEmployeeMovementStepConfig)." });

            int currentStepNo = steps.First(s => s.status == StepStatus.Pending).no;
            bool currentIsApply = steps.First(s => s.status == StepStatus.Pending).code == "APPLY";

            using var tx = conn.BeginTransaction();
            var newId = Convert.ToInt64(Scalar(conn, tx, @"
INSERT INTO dbo.tblEmployeeMovementRequest
 (EmployeeId, Ecode, IsLocationChange, IsDeptChange, IsRMChange, IsDesignationChange,
  FromLocationId, ToLocationId, FromDepartmentId, ToDepartmentId,
  FromSubDepartmentId1, ToSubDepartmentId1, FromSubDepartmentId2, ToSubDepartmentId2, FromSubDepartmentId3, ToSubDepartmentId3,
  FromDesignationId, ToDesignationId, FromReportHeadEcode, ToReportHeadEcode,
  EffectiveDate, Reason, ProposedCTC, Remarks, SeatCheckJson, StatusId, CurrentStepNo, CreatedOn, CreatedBy,
  LocationTransferType, TempToDate)
OUTPUT INSERTED.Id
VALUES
 (@EmployeeId, @Ecode, @IsLoc, @IsDept, @IsRm, @IsDesg,
  @FromLoc, @ToLoc, @FromDept, @ToDept,
  @FromSd1, @ToSd1, @FromSd2, @ToSd2, @FromSd3, @ToSd3,
  @FromDesg, @ToDesg, @FromRm, @ToRm,
  @Eff, @Reason, @Ctc, @Remarks, @Seat, @Status, @StepNo, GETDATE(), @By,
  @TType, @TTo)",
                P("@EmployeeId", employeeId), P("@Ecode", empEcode),
                P("@IsLoc", isLoc), P("@IsDept", isDept), P("@IsRm", isRm), P("@IsDesg", isDesg),
                P("@FromLoc", curLoc), P("@ToLoc", isLoc ? dto.ToLocationId : null),
                P("@FromDept", curDept), P("@ToDept", isDept ? dto.ToDepartmentId : null),
                P("@FromSd1", curSd1), P("@ToSd1", isDept ? dto.ToSubDepartmentId1 : null),
                P("@FromSd2", curSd2), P("@ToSd2", isDept ? dto.ToSubDepartmentId2 : null),
                P("@FromSd3", curSd3), P("@ToSd3", isDept ? dto.ToSubDepartmentId3 : null),
                P("@FromDesg", curDesg), P("@ToDesg", isDesg ? dto.ToDesignationId : null),
                P("@FromRm", curRm.Length > 0 ? curRm : null), P("@ToRm", isRm ? newRm : null),
                P("@TType", transferType), P("@TTo", tempToDate),
                P("@Eff", dto.EffectiveDate.Date), P("@Reason", dto.Reason.Trim()), P("@Ctc", dto.ProposedCTC),
                P("@Remarks", string.IsNullOrWhiteSpace(dto.Remarks) ? null : dto.Remarks.Trim()), P("@Seat", seatJson),
                P("@Status", currentIsApply ? RequestStatus.Approved : RequestStatus.Pending), P("@StepNo", currentStepNo),
                P("@By", caller.EmployeeId.ToString())));

            string requestNo = $"EM-{DateTime.Today:yyyyMM}-{newId:00000}";
            Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementRequest SET RequestNo = @No WHERE Id = @Id", P("@No", requestNo), P("@Id", newId));

            foreach (var s in steps)
            {
                Exec(conn, tx, @"
INSERT INTO dbo.tblEmployeeMovementStep (RequestId, StepNo, StepCode, StepName, ApproverType, ApproverRole, ApproverEcode, StatusId, Remarks, ActionOn)
VALUES (@R, @No, @Code, @Name, @Type, @Role, @Ecode, @Status, @Remarks, CASE WHEN @Status = 9 THEN GETDATE() END)",
                    P("@R", newId), P("@No", s.no), P("@Code", s.code), P("@Name", s.name), P("@Type", s.type),
                    P("@Role", s.role), P("@Ecode", s.ecode), P("@Status", s.status), P("@Remarks", s.remarks));
            }
            tx.Commit();

            return Ok(new { status = true, message = $"Movement request {requestNo} raised.", data = new { id = newId, requestNo, warnings } });
        }

        // GET api/EmployeeMovement/List?scope=pending|mine|all&status=4
        [HttpGet("List")]
        public IActionResult List([FromQuery] string scope = "pending", [FromQuery] int? status = null)
        {
            using var conn = Open();
            var caller = GetCaller(conn);
            scope = (scope ?? "pending").Trim().ToLowerInvariant();

            List<Dictionary<string, object?>> rows;
            if (scope == "mine")
            {
                rows = Query(conn, null, RequestSelect + (caller.OwnOnly ? " WHERE r.EmployeeId = @Emp" : " WHERE (r.CreatedBy = @By OR r.EmployeeId = @Emp)") + " ORDER BY r.Id DESC",
                    P("@By", caller.EmployeeId.ToString()), P("@Emp", caller.EmployeeId));
            }
            else if (scope == "all")
            {
                if (!caller.CanSeeAll) return StatusCode(403, new { status = false, message = "Only HR / HR Head / admin can see all requests." });
                rows = Query(conn, null, "SELECT TOP 5000 * FROM (" + RequestSelect + ") x WHERE (@S IS NULL OR x.StatusId = @S) ORDER BY x.Id DESC",
                    P("@S", status));
            }
            else if (scope == "approved" || scope == "rejected")
            {
                // Like the regularize page's Approved / Rejected tabs: HR / admin see every approved
                // (incl. completed) or rejected request; anyone else sees the ones they acted on at
                // any level, plus their own / raised requests that ended that way.
                bool approved = scope == "approved";
                string reqStatus = approved ? "1, 6" : "2";
                string where = caller.CanSeeAll
                    ? $" WHERE r.StatusId IN ({reqStatus})"
                    : $@" WHERE EXISTS (SELECT 1 FROM dbo.tblEmployeeMovementStep s2 WHERE s2.RequestId = r.Id AND s2.ActionBy = @Ecode AND s2.StatusId = @StepStatus)
                          OR ((r.CreatedBy = @By OR r.EmployeeId = @Emp) AND r.StatusId IN ({reqStatus}))";
                rows = Query(conn, null, "SELECT TOP 5000 * FROM (" + RequestSelect + where + ") x ORDER BY x.Id DESC",
                    P("@Ecode", caller.Ecode), P("@StepStatus", approved ? 1 : 2),
                    P("@By", caller.EmployeeId.ToString()), P("@Emp", caller.EmployeeId));
            }
            else
            {
                rows = Query(conn, null, RequestSelect + " WHERE r.StatusId IN (1, 4) AND cs.Id IS NOT NULL ORDER BY r.Id",
                    Array.Empty<SqlParameter>());
                AttachAltApprovers(conn, null, rows);
                rows = rows.Where(r => CanActOnCurrentStep(caller, r)).ToList();
            }

            if (scope != "pending") AttachAltApprovers(conn, null, rows);
            foreach (var r in rows) r["canAct"] = CanActOnCurrentStep(caller, r);
            AttachSteps(conn, rows);
            return Ok(new { status = true, data = rows });
        }

        // GET api/EmployeeMovement/5 -- request + full step trail.
        [HttpGet("{id:long}")]
        public IActionResult Get(long id)
        {
            using var conn = Open();
            var caller = GetCaller(conn);
            var req = LoadRequest(conn, null, id);
            if (req == null) return NotFound(new { status = false, message = "Request not found." });

            bool involved = caller.CanSeeAll
                || Convert.ToString(req["CreatedBy"]) == caller.EmployeeId.ToString()
                || Convert.ToInt64(req["EmployeeId"]) == caller.EmployeeId
                || CanActOnCurrentStep(caller, req)
                || Query(conn, null, "SELECT 1 AS x FROM dbo.tblEmployeeMovementStep WHERE RequestId = @R AND ApproverEcode = @E",
                       P("@R", id), P("@E", caller.Ecode)).Any();
            if (!involved) return StatusCode(403, new { status = false, message = "You are not part of this request." });

            req["canAct"] = CanActOnCurrentStep(caller, req);
            req["canCancel"] = CanCancel(caller, req);
            var steps = LoadSteps(conn, null, id);
            return Ok(new { status = true, data = new { request = req, steps } });
        }

        // GET api/EmployeeMovement/History?ecode=V53049 -- every movement request of one employee
        // (any status, newest first) with its full approval trail. HR / HR Head / admin, the
        // employee themselves, or their current RM.
        [HttpGet("History")]
        public IActionResult History([FromQuery] string ecode)
        {
            if (string.IsNullOrWhiteSpace(ecode)) return BadRequest(new { status = false, message = "E-code is required." });
            using var conn = Open();
            var caller = GetCaller(conn);
            var emp = LoadEmployee(conn, null, ecode.Trim());
            if (emp == null) return NotFound(new { status = false, message = "Employee not found." });

            string empEcode = (emp["Ecode"] as string ?? string.Empty).Trim();
            bool allowed = caller.CanSeeAll
                || caller.IsSelf(empEcode)
                || (!caller.OwnOnly && caller.IsSelf(emp["ReportHeadEcode"] as string));
            if (!allowed) return StatusCode(403, new { status = false, message = caller.OwnOnly ? "You can see your own movement history only." : "Only HR, the employee or their reporting manager can see this history." });

            var requests = Query(conn, null, RequestSelect + " WHERE r.EmployeeId = @E ORDER BY r.Id DESC", P("@E", emp["EmployeeId"]));
            var steps = Query(conn, null, @"
SELECT s.RequestId, s.StepNo, s.StepCode, s.StepName, s.ApproverType, s.ApproverRole, s.ApproverEcode, a.FullName AS ApproverName,
       s.StatusId, s.ActionBy, s.ActionByName, s.ActionOn, s.Remarks, s.ChecklistJson
FROM dbo.tblEmployeeMovementStep s
JOIN dbo.tblEmployeeMovementRequest r ON r.Id = s.RequestId
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName FROM dbo.tblEmployee x WHERE x.Ecode = s.ApproverEcode ORDER BY x.IsActive DESC) a
WHERE r.EmployeeId = @E
ORDER BY s.RequestId DESC, s.StepNo", P("@E", emp["EmployeeId"]));

            foreach (var r in requests)
            {
                long rid = Convert.ToInt64(r["Id"]);
                r["steps"] = steps.Where(s => Convert.ToInt64(s["RequestId"]) == rid).ToList();
            }
            return Ok(new { status = true, data = new { employee = emp, requests } });
        }

        // POST api/EmployeeMovement/5/Action  { action: "approve" | "reject", remarks, checklistJson }
        [HttpPost("{id:long}/Action")]
        public IActionResult Action(long id, [FromBody] EmployeeMovementActionDto dto)
        {
            string action = (dto?.Action ?? string.Empty).Trim().ToLowerInvariant();
            if (action != "approve" && action != "reject")
                return BadRequest(new { status = false, message = "Action must be approve or reject." });
            string? remarks = string.IsNullOrWhiteSpace(dto!.Remarks) ? null : dto.Remarks.Trim();
            if (action == "reject" && remarks == null)
                return BadRequest(new { status = false, message = "Remarks are required to reject." });

            using var conn = Open();
            var caller = GetCaller(conn);
            using var tx = conn.BeginTransaction(IsolationLevel.Serializable);

            var req = LoadRequest(conn, tx, id);
            if (req == null) return NotFound(new { status = false, message = "Request not found." });
            int reqStatus = Convert.ToInt32(req["StatusId"]);
            if (reqStatus != RequestStatus.Pending && reqStatus != RequestStatus.Approved)
                return BadRequest(new { status = false, message = "This request is already closed." });
            if (req["CurrentStepId"] == null)
                return BadRequest(new { status = false, message = "This request has no pending step." });
            if (!CanActOnCurrentStep(caller, req))
                return StatusCode(403, new { status = false, message = $"This step is waiting on {DescribeApprover(req)}." });

            long stepId = Convert.ToInt64(req["CurrentStepId"]);
            string stepCode = req["CurrentStepCode"] as string ?? string.Empty;
            string actor = caller.Ecode.Length > 0 ? caller.Ecode : caller.EmployeeId.ToString();

            if (action == "reject")
            {
                Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementStep SET StatusId = 2, ActionBy = @By, ActionByName = @Name, ActionOn = GETDATE(), Remarks = @Rem WHERE Id = @S",
                    P("@By", actor), P("@Name", caller.Name), P("@Rem", remarks), P("@S", stepId));
                Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementStep SET StatusId = 9, Remarks = 'Closed -- request rejected.', ActionOn = GETDATE() WHERE RequestId = @R AND StatusId = 0",
                    P("@R", id));
                Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementRequest SET StatusId = 2, CurrentStepNo = NULL, UpdatedOn = GETDATE(), UpdatedBy = @By WHERE Id = @R",
                    P("@By", caller.EmployeeId.ToString()), P("@R", id));
                tx.Commit();
                return Ok(new { status = true, message = $"{req["RequestNo"]} rejected." });
            }

            // ---- approve: step-specific gates
            string? seatNote = null;
            if (stepCode == "HR_HEAD")
            {
                // BGT seat check at HR Head approval (01-Dec-2026): it no longer blocks the approval.
                // Vacant seat in the target pool -> a seat number is allotted (BGTSEATAssignment row);
                // no vacant seat -> the employee goes to EXCESS. Recorded on the request.
                if (!HasSeatAllotColumns(conn, tx))
                    return BadRequest(new { status = false, message = "BGT seat allotment is not set up yet -- run Alter_EmployeeMovementRequest_AddSeatAllot_20261201.sql first." });
                seatNote = AllotSeat(conn, tx, req, actor);
            }
            if (stepCode == "HRBP")
            {
                // Re-validate the new RM: they may have left since the request was raised.
                if (Convert.ToBoolean(req["IsRMChange"]))
                {
                    var rmErr = ValidateNewRm(conn, tx, (req["Ecode"] as string ?? "").Trim(), (req["ToReportHeadEcode"] as string ?? "").Trim());
                    if (rmErr != null) return BadRequest(new { status = false, message = rmErr });
                }
            }

            if (stepCode == "APPLY")
            {
                // Requests raised while the matrix still had a manual Apply step.
                var eff = Convert.ToDateTime(req["EffectiveDate"]).Date;
                if (eff > DateTime.Today)
                    return BadRequest(new { status = false, message = $"Can be applied on or after the effective date ({eff:dd-MMM-yyyy})." });
                var applyErr = ApplyToMaster(conn, tx, req, caller.EmployeeId.ToString(), ClientIp());
                if (applyErr != null) return BadRequest(new { status = false, message = applyErr });
            }

            Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementStep SET StatusId = 1, ActionBy = @By, ActionByName = @Name, ActionOn = GETDATE(), Remarks = @Rem, ChecklistJson = @Chk WHERE Id = @S",
                P("@By", actor), P("@Name", caller.Name), P("@Rem", remarks), P("@Chk", string.IsNullOrWhiteSpace(dto.ChecklistJson) ? null : dto.ChecklistJson), P("@S", stepId));

            // Next waiting approval. A manual APPLY step is never waited on: once the last
            // approval is done the change goes to the Employee Master by itself.
            var next = Query(conn, tx, "SELECT TOP 1 Id, StepNo, StepCode FROM dbo.tblEmployeeMovementStep WHERE RequestId = @R AND StatusId = 0 AND StepCode <> 'APPLY' ORDER BY StepNo",
                P("@R", id)).FirstOrDefault();
            string by = caller.EmployeeId.ToString();
            string message;
            if (next != null)
            {
                Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementStep SET StatusId = 4 WHERE Id = @S", P("@S", next["Id"]));
                Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementRequest SET StatusId = 4, CurrentStepNo = @No, UpdatedOn = GETDATE(), UpdatedBy = @By WHERE Id = @R",
                    P("@No", next["StepNo"]), P("@By", by), P("@R", id));
                message = $"{req["RequestNo"]} approved and moved to the next step.";
            }
            else if (stepCode == "APPLY")
            {
                MarkApplied(conn, tx, id, by);
                message = $"{req["RequestNo"]} applied to the Employee Master and closed.";
            }
            else
            {
                // Final approval done.
                CloseApplyStep(conn, tx, id, "Not needed -- applied automatically after final approval.");
                var eff = Convert.ToDateTime(req["EffectiveDate"]).Date;
                string? applyErr = eff <= DateTime.Today ? ApplyToMaster(conn, tx, req, by, ClientIp()) : "not yet";
                if (applyErr == null)
                {
                    MarkApplied(conn, tx, id, by);
                    message = $"{req["RequestNo"]} approved and applied to the Employee Master.";
                }
                else
                {
                    Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementRequest SET StatusId = 1, CurrentStepNo = NULL, UpdatedOn = GETDATE(), UpdatedBy = @By WHERE Id = @R",
                        P("@By", by), P("@R", id));
                    message = eff > DateTime.Today
                        ? $"{req["RequestNo"]} approved -- it will be applied to the Employee Master automatically on {eff:dd-MMM-yyyy}."
                        : $"{req["RequestNo"]} approved, but the Employee Master could not be updated yet: {applyErr} It is retried automatically every day.";
                }
            }
            if (seatNote != null) message += " " + seatNote;
            tx.Commit();
            return Ok(new { status = true, message });
        }

        // POST api/EmployeeMovement/ApplyDue -- apply every fully-approved request whose effective
        // date has come (the nightly job does the same). HR / HR Head / admin.
        [HttpPost("ApplyDue")]
        public IActionResult ApplyDue()
        {
            using (var conn = Open())
            {
                var caller = GetCaller(conn);
                if (!caller.CanSeeAll && !caller.CanApproveAll) return StatusCode(403, new { status = false, message = "Only HR / HR Head / admin can run this." });
            }
            var (applied, failed) = ApplyDueRequests(_config.GetConnectionString("DefaultConnection")!, _ => { });
            return Ok(new { status = true, message = $"{applied} request(s) applied to the Employee Master" + (failed > 0 ? $", {failed} could not be applied yet." : "."), data = new { applied, failed } });
        }

        // POST api/EmployeeMovement/5/Cancel -- by whoever raised it, or HR / admin, while still open.
        [HttpPost("{id:long}/Cancel")]
        public IActionResult Cancel(long id, [FromBody] EmployeeMovementCancelDto? dto)
        {
            using var conn = Open();
            var caller = GetCaller(conn);
            using var tx = conn.BeginTransaction();
            var req = LoadRequest(conn, tx, id);
            if (req == null) return NotFound(new { status = false, message = "Request not found." });
            if (!CanCancel(caller, req)) return StatusCode(403, new { status = false, message = "Only the person who raised it, HR or admin can cancel an open request." });

            string remarks = string.IsNullOrWhiteSpace(dto?.Remarks) ? "Cancelled." : "Cancelled: " + dto!.Remarks!.Trim();
            Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementStep SET StatusId = 9, Remarks = @Rem, ActionBy = @By, ActionByName = @Name, ActionOn = GETDATE() WHERE RequestId = @R AND StatusId IN (0, 4)",
                P("@Rem", remarks), P("@By", caller.Ecode), P("@Name", caller.Name), P("@R", id));
            Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementRequest SET StatusId = 7, CurrentStepNo = NULL, UpdatedOn = GETDATE(), UpdatedBy = @By WHERE Id = @R",
                P("@By", caller.EmployeeId.ToString()), P("@R", id));
            tx.Commit();
            return Ok(new { status = true, message = $"{req["RequestNo"]} cancelled." });
        }

        // ---------------------------------------------------------------- apply to master

        // Writes an approved request to the Employee Master (temporal tblEmployee -> Employee
        // Change Log) or, for a temporary location, creates the AssignLocationHistory posting.
        // Returns a reason (nothing written) when it cannot be applied now; throws if a write fails
        // midway so the caller's transaction rolls back.
        internal static string? ApplyToMaster(SqlConnection conn, SqlTransaction tx, Dictionary<string, object?> req, string by, string ip)
        {
            var emp = Query(conn, tx, "SELECT IsActive, IsDeleted, DateOfLeft FROM dbo.tblEmployee WHERE EmployeeId = @E", P("@E", req["EmployeeId"])).FirstOrDefault();
            if (emp == null || !IsActiveEmployee(emp))
                return "Employee is no longer active -- cancel this request instead.";

            bool isTempLoc = Convert.ToBoolean(req["IsLocationChange"])
                             && string.Equals(req["LocationTransferType"] as string, TransferTypes.Temporary, StringComparison.OrdinalIgnoreCase);
            if (isTempLoc && req["TempToDate"] != null && Convert.ToDateTime(req["TempToDate"]).Date < DateTime.Today)
                return $"The temporary period ended on {Convert.ToDateTime(req["TempToDate"]):dd-MMM-yyyy} -- cancel this request instead.";

            bool masterChanges = Convert.ToBoolean(req["IsDeptChange"]) || Convert.ToBoolean(req["IsRMChange"]) || Convert.ToBoolean(req["IsDesignationChange"])
                                 || (Convert.ToBoolean(req["IsLocationChange"]) && !isTempLoc);
            long id = Convert.ToInt64(req["Id"]);

            int n = !masterChanges ? 1 : Exec(conn, tx, @"
UPDATE e SET
    LocationId       = CASE WHEN r.IsLocationChange    = 1 AND ISNULL(r.LocationTransferType, 'PERMANENT') <> 'TEMPORARY'
                                                               THEN r.ToLocationId       ELSE e.LocationId       END,
    DepartmentId     = CASE WHEN r.IsDeptChange        = 1 THEN r.ToDepartmentId     ELSE e.DepartmentId     END,
    SubDepartmentId1 = CASE WHEN r.IsDeptChange        = 1 THEN r.ToSubDepartmentId1 ELSE e.SubDepartmentId1 END,
    SubDepartmentId2 = CASE WHEN r.IsDeptChange        = 1 THEN r.ToSubDepartmentId2 ELSE e.SubDepartmentId2 END,
    SubDepartmentId3 = CASE WHEN r.IsDeptChange        = 1 THEN r.ToSubDepartmentId3 ELSE e.SubDepartmentId3 END,
    DesignationId    = CASE WHEN r.IsDesignationChange = 1 THEN r.ToDesignationId    ELSE e.DesignationId    END,
    ReportHeadEcode  = CASE WHEN r.IsRMChange          = 1 THEN r.ToReportHeadEcode  ELSE e.ReportHeadEcode  END,
    UpdatedBy = @By, UpdatedOn = GETDATE(), UpdatedIp = @Ip
FROM dbo.tblEmployee e
JOIN dbo.tblEmployeeMovementRequest r ON r.EmployeeId = e.EmployeeId
WHERE r.Id = @R", P("@By", by), P("@Ip", ip), P("@R", id));
            if (n != 1)
                throw new InvalidOperationException($"Employee master update affected {n} rows -- nothing was applied.");

            if (isTempLoc)
            {
                // Pre-approved temporary posting, whole last day included (geofence compares
                // ReleasedOnDate > now). Dept / designation = the employee's (post-update) values.
                var assignId = Scalar(conn, tx, @"
INSERT INTO dbo.AssignLocationHistory
 (EmployeeId, CandidateId, AssignedLocation, AssignedReason, IsActive, AssignedOnDate, ReleasedOnDate,
  TransferApprovalStatus, IsReportingHeadApproval, IsHRApproval, PermanentTransfer, TemporaryTransfer,
  designationid, departmentid, IsDeleted, CreatedOn, CreatedBy)
OUTPUT INSERTED.AssignLocationHistoryId
SELECT e.EmployeeId, e.CandidateId, r.ToLocationId, 'temporary transfer', 1, r.EffectiveDate,
       DATEADD(SECOND, 86399, CAST(r.TempToDate AS datetime)),
       1, 1, 1, 0, 1,
       e.DesignationId, e.DepartmentId, 0, GETDATE(), @By
FROM dbo.tblEmployeeMovementRequest r
JOIN dbo.tblEmployee e ON e.EmployeeId = r.EmployeeId
WHERE r.Id = @R", P("@By", by), P("@R", id))
                    ?? throw new InvalidOperationException("Temporary posting could not be created -- nothing was applied.");
                Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementRequest SET AssignLocationHistoryId = @A WHERE Id = @R",
                    P("@A", Convert.ToInt32(assignId)), P("@R", id));
            }
            return null;
        }

        private static void MarkApplied(SqlConnection conn, SqlTransaction tx, long id, string by) =>
            Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementRequest SET StatusId = 6, CurrentStepNo = NULL, AppliedOn = GETDATE(), AppliedBy = @By, UpdatedOn = GETDATE(), UpdatedBy = @By WHERE Id = @R",
                P("@By", by), P("@R", id));

        // Old requests may still carry a manual APPLY step -- close it, it is no longer waited on.
        private static void CloseApplyStep(SqlConnection conn, SqlTransaction tx, long id, string remark) =>
            Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementStep SET StatusId = 9, Remarks = @Rem, ActionOn = GETDATE() WHERE RequestId = @R AND StepCode = 'APPLY' AND StatusId IN (0, 4)",
                P("@Rem", remark), P("@R", id));

        // Fully-approved requests whose effective date has come -> Employee Master. Used by the
        // nightly EmployeeMovementApplyService and by POST ApplyDue. One transaction per request;
        // a failed request stays "Approved" and is retried next run.
        internal static (int applied, int failed) ApplyDueRequests(string connectionString, Action<string> log)
        {
            int applied = 0, failed = 0;
            using var conn = new SqlConnection(connectionString);
            conn.Open();
            var due = Query(conn, null, @"
SELECT r.Id FROM dbo.tblEmployeeMovementRequest r
WHERE r.StatusId = 1 AND r.EffectiveDate <= CAST(GETDATE() AS date)
  AND NOT EXISTS (SELECT 1 FROM dbo.tblEmployeeMovementStep s WHERE s.RequestId = r.Id AND s.StatusId IN (0, 4) AND s.StepCode <> 'APPLY')
ORDER BY r.Id");
            foreach (var d in due)
            {
                long id = Convert.ToInt64(d["Id"]);
                using var tx = conn.BeginTransaction(IsolationLevel.Serializable);
                try
                {
                    var req = LoadRequest(conn, tx, id);
                    if (req == null || Convert.ToInt32(req["StatusId"]) != RequestStatus.Approved) { tx.Rollback(); continue; }

                    // Recorded as the final approver (so the change log shows a person), else SYSTEM.
                    string by = Query(conn, tx, @"
SELECT TOP 1 CAST(e.EmployeeId AS varchar(30)) AS Id FROM dbo.tblEmployeeMovementStep s
JOIN dbo.tblEmployee e ON e.Ecode = s.ActionBy
WHERE s.RequestId = @R AND s.StatusId = 1 ORDER BY s.StepNo DESC", P("@R", id)).FirstOrDefault()?["Id"] as string ?? "SYSTEM";

                    var err = ApplyToMaster(conn, tx, req, by, "auto-apply");
                    if (err != null)
                    {
                        tx.Rollback(); failed++;
                        log($"{req["RequestNo"]}: not applied -- {err}");
                        continue;
                    }
                    CloseApplyStep(conn, tx, id, "Applied automatically on the effective date.");
                    MarkApplied(conn, tx, id, by);
                    tx.Commit(); applied++;
                    log($"{req["RequestNo"]}: applied to the Employee Master.");
                }
                catch (Exception ex)
                {
                    try { tx.Rollback(); } catch { /* already rolled back */ }
                    failed++;
                    log($"request {id}: apply failed -- {ex.Message}");
                }
            }
            return (applied, failed);
        }

        // ---------------------------------------------------------------- store / department hierarchy

        // Head Office / Central = STCode RH* (RH01, RH02); every other location is a store.
        private static bool IsHeadOffice(SqlConnection conn, SqlTransaction? tx, int? locationId)
        {
            if (!locationId.HasValue) return false;
            string st = (Query(conn, tx, "SELECT TOP 1 STCode FROM dbo.tblLocation WHERE LocationId = @L", P("@L", locationId)).FirstOrDefault()?["STCode"] as string ?? string.Empty).Trim();
            return st.StartsWith("RH", StringComparison.OrdinalIgnoreCase);
        }

        private static string? EmployeeName(SqlConnection conn, SqlTransaction? tx, string? ecode) =>
            string.IsNullOrWhiteSpace(ecode) ? null
            : Query(conn, tx, "SELECT TOP 1 [FULL NAME] AS N FROM dbo.tblEmployee WHERE Ecode = @E ORDER BY IsActive DESC", P("@E", ecode)).FirstOrDefault()?["N"] as string;

        // Walks up ReportHeadEcode from startEcode (not counting it) through active employees and
        // returns the first one whose designation matches.
        private static string? WalkUpTo(SqlConnection conn, SqlTransaction? tx, string? startEcode, Func<string, bool> isTarget, int maxLevels)
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            string? cur = startEcode;
            for (int i = 0; i <= maxLevels && !string.IsNullOrWhiteSpace(cur) && seen.Add(cur); i++)
            {
                var row = Query(conn, tx, @"
SELECT TOP 1 e.Ecode, e.ReportHeadEcode, g.DesignationName FROM dbo.tblEmployee e
LEFT JOIN dbo.tblDesignation g ON g.DesignationId = e.DesignationId
WHERE e.Ecode = @E AND e.IsActive = 1 ORDER BY e.EmployeeId DESC", P("@E", cur)).FirstOrDefault();
                if (row == null) return null;
                if (i > 0 && isTarget((row["DesignationName"] as string ?? string.Empty).Trim())) return (row["Ecode"] as string)?.Trim();
                cur = (row["ReportHeadEcode"] as string)?.Trim();
            }
            return null;
        }

        // Cluster Manager of a store: from the store's login account (Ecode = STCode) up the
        // reporting chain to the first CLUSTER MANAGER (set on the Store Reporting Manager page).
        private static (string? ecode, string? error) StoreClusterManager(SqlConnection conn, SqlTransaction? tx, int? locationId)
        {
            string st = (Query(conn, tx, "SELECT TOP 1 STCode FROM dbo.tblLocation WHERE LocationId = @L", P("@L", locationId)).FirstOrDefault()?["STCode"] as string ?? string.Empty).Trim();
            if (st.Length == 0) return (null, "The store has no store code, so its Cluster Manager cannot be found.");
            string? cm = WalkUpTo(conn, tx, st, d => d.Contains("CLUSTER MANAGER", StringComparison.OrdinalIgnoreCase)
                                                     || string.Equals(d, "CM", StringComparison.OrdinalIgnoreCase), 4);
            return cm != null ? (cm, null)
                : (null, $"Store {st} has no Cluster Manager in its reporting chain -- set the store's reporting manager on the Store Reporting Manager page.");
        }

        // Zonal Manager of a store: from its Cluster Manager up to the first "Zonal Manager".
        private static (string? ecode, string? error) StoreZonalManager(SqlConnection conn, SqlTransaction? tx, int? locationId)
        {
            var cm = StoreClusterManager(conn, tx, locationId);
            if (cm.ecode == null) return cm;
            string? zm = WalkUpTo(conn, tx, cm.ecode, d => string.Equals(d, "Zonal Manager", StringComparison.OrdinalIgnoreCase), 5);
            return zm != null ? (zm, null) : (null, $"No Zonal Manager found above Cluster Manager {cm.ecode} -- check the reporting chain.");
        }

        // HOD of a department (Head Office approvals), from tblDepartmentHOD. For the HR department
        // HOD 2 / HOD 3 (tblDepartmentHODAdditional) stand in when HOD 1 is not set or not active;
        // whoever is named here, any active HOD of the department may act (see AttachAltApprovers).
        private static (string? ecode, string? error) DepartmentHod(SqlConnection conn, SqlTransaction? tx, int? departmentId)
        {
            var row = Query(conn, tx, @"
SELECT TOP 1 d.DepartmentName, h.HODEcode, e.IsActive AS HodActive FROM dbo.tblDepartment d
LEFT JOIN dbo.tblDepartmentHOD h ON h.DepartmentId = d.DepartmentId AND h.IsActive = 1
OUTER APPLY (SELECT TOP 1 x.IsActive FROM dbo.tblEmployee x WHERE x.Ecode = h.HODEcode ORDER BY x.IsActive DESC) e
WHERE d.DepartmentId = @D", P("@D", departmentId)).FirstOrDefault();
            if (row == null) return (null, "Employee has no department, so the HOD cannot be found.");
            string? hod = (row["HODEcode"] as string)?.Trim();
            bool hodActive = row["HodActive"] is bool a && a;
            if (!string.IsNullOrEmpty(hod) && hodActive) return (hod, null);

            var stand_in = DepartmentHodEcodes(conn, tx, departmentId).FirstOrDefault(x => x.slot > 1 && x.active);
            if (stand_in.ecode != null) return (stand_in.ecode, null);
            if (string.IsNullOrEmpty(hod)) return (null, $"Set the HOD for department {row["DepartmentName"]} in the Department HOD tab.");
            return (null, $"The HOD of department {row["DepartmentName"]} ({hod}) is not active -- update it in the Department HOD tab.");
        }

        // ---------------------------------------------------------------- multiple HODs (HR department)

        private const int MaxHods = 3;
        // Departments allowed HOD 2 / HOD 3 (by name, so the id may differ between dev and prod).
        private static readonly HashSet<string> MultiHodDepartments = new(StringComparer.OrdinalIgnoreCase) { "HR" };
        private static bool IsMultiHodDepartment(string? name) => name != null && MultiHodDepartments.Contains(name.Trim());

        private static bool HasAdditionalHodTable(SqlConnection conn, SqlTransaction? tx) =>
            Scalar(conn, tx, "SELECT OBJECT_ID('dbo.tblDepartmentHODAdditional', 'U')") is int;

        // Every HOD set for a department: slot 1 from tblDepartmentHOD, slots 2-3 from the additional table.
        private static List<(int slot, string? ecode, bool active)> DepartmentHodEcodes(SqlConnection conn, SqlTransaction? tx, int? departmentId)
        {
            var list = new List<(int, string?, bool)>();
            if (departmentId == null) return list;
            string sql = @"
SELECT 1 AS Slot, h.HODEcode, e.IsActive FROM dbo.tblDepartmentHOD h
OUTER APPLY (SELECT TOP 1 x.IsActive FROM dbo.tblEmployee x WHERE x.Ecode = h.HODEcode ORDER BY x.IsActive DESC) e
WHERE h.DepartmentId = @D AND h.IsActive = 1";
            if (HasAdditionalHodTable(conn, tx))
                sql += @"
UNION ALL
SELECT a.Slot, a.HODEcode, e.IsActive FROM dbo.tblDepartmentHODAdditional a
OUTER APPLY (SELECT TOP 1 x.IsActive FROM dbo.tblEmployee x WHERE x.Ecode = a.HODEcode ORDER BY x.IsActive DESC) e
WHERE a.DepartmentId = @D AND a.IsActive = 1";
            foreach (var r in Query(conn, tx, sql + " ORDER BY Slot", P("@D", departmentId)))
                list.Add((Convert.ToInt32(r["Slot"]), (r["HODEcode"] as string)?.Trim().ToUpperInvariant(), r["IsActive"] is bool b && b));
            return list;
        }

        // A Head Office Transferring / Receiving HOD step of a department with more than one HOD can be
        // approved by ANY of its active HODs: adds "CurrentAltApprovers" (E-codes) and
        // "CurrentAltApproverNames" ("NAME-ECODE") to each row whose current step is such a step.
        // The final HR Head step (10-Dec-2026): besides its configured approver, ANY active HOD of the
        // HR department (HOD 1 / 2 / 3 in the Department HOD tab) may approve it.
        private static void AttachAltApprovers(SqlConnection conn, SqlTransaction? tx, IEnumerable<Dictionary<string, object?>> rows)
        {
            var list = rows.Where(r => r != null && (r["CurrentStepCode"] as string) is "LOC_RELEASE" or "LOC_RECEIVE" or "HR_HEAD").ToList();
            if (list.Count == 0 || !HasAdditionalHodTable(conn, tx)) return;
            var cache = new Dictionary<int, List<(int slot, string? ecode, bool active)>>();
            List<string>? hrHeads = null;
            foreach (var r in list)
            {
                if ((r["CurrentStepCode"] as string) == "HR_HEAD")
                {
                    hrHeads ??= HrDepartmentHodEcodes(conn, tx);
                    string cfg = (r["CurrentApproverEcode"] as string ?? string.Empty).Trim().ToUpperInvariant();
                    var heads = (cfg.Length > 0 ? new[] { cfg } : Array.Empty<string>()).Concat(hrHeads).Distinct().ToList();
                    if (heads.Count < 2) continue;
                    r["CurrentAltApprovers"] = heads;
                    r["CurrentAltApproverNames"] = string.Join(" / ", heads.Select(e =>
                        $"{string.Join(' ', (EmployeeName(conn, tx, e) ?? string.Empty).Split(' ', StringSplitOptions.RemoveEmptyEntries))}-{e}"));
                    continue;
                }
                bool receive = (r["CurrentStepCode"] as string) == "LOC_RECEIVE";
                string st = ((receive ? r["ToStCode"] : r["FromStCode"]) as string ?? string.Empty).Trim();
                if (!st.StartsWith("RH", StringComparison.OrdinalIgnoreCase)) continue;   // store: Cluster Manager, single approver
                int? dept = AsInt(receive && r["IsDeptChange"] is bool dc && dc ? r["ToDepartmentId"] : r["FromDepartmentId"]);
                if (dept == null) continue;
                if (!cache.TryGetValue(dept.Value, out var hods)) cache[dept.Value] = hods = DepartmentHodEcodes(conn, tx, dept);
                var active = hods.Where(h => h.active && h.ecode != null).Select(h => h.ecode!).Distinct().ToList();
                string appr = (r["CurrentApproverEcode"] as string ?? string.Empty).Trim().ToUpperInvariant();
                if (active.Count < 2 || !hods.Any(h => h.ecode == appr)) continue;   // only when the step is with this department's HODs
                r["CurrentAltApprovers"] = active;
                r["CurrentAltApproverNames"] = string.Join(" / ", active.Select(e =>
                    $"{string.Join(' ', (EmployeeName(conn, tx, e) ?? string.Empty).Split(' ', StringSplitOptions.RemoveEmptyEntries))}-{e}"));
            }
        }

        // Active HODs (slots 1-3) of the HR department(s), resolved by name since ids differ dev vs prod.
        private static List<string> HrDepartmentHodEcodes(SqlConnection conn, SqlTransaction? tx)
        {
            var ids = Query(conn, tx, "SELECT DepartmentId, DepartmentName FROM dbo.tblDepartment")
                .Where(d => IsMultiHodDepartment(d["DepartmentName"] as string))
                .Select(d => AsInt(d["DepartmentId"]));
            return ids.SelectMany(id => DepartmentHodEcodes(conn, tx, id))
                .Where(h => h.active && !string.IsNullOrEmpty(h.ecode))
                .Select(h => h.ecode!).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        }

        // ---------------------------------------------------------------- rules

        // Day of month after which payroll-impacting changes roll to next month's payroll (BRD rule 3).
        // Warning only; HR Head to confirm the actual cut-off.
        private const int PayrollCutoffDay = 25;

        private static bool IsActiveEmployee(Dictionary<string, object?> emp) =>
            emp["IsActive"] is bool a && a
            && !(emp["IsDeleted"] is bool d && d)
            && emp["DateOfLeft"] == null;

        private static bool CanActOnCurrentStep(Caller caller, Dictionary<string, object?> req)
        {
            if (req["CurrentStepId"] == null) return false;
            int st = Convert.ToInt32(req["StatusId"]);
            if (st != RequestStatus.Pending && st != RequestStatus.Approved) return false;
            if (caller.CanApproveAll) return true;   // IT Superadmin, or "Approve Any Step" in the RBAC panel
            string type = (req["CurrentApproverType"] as string ?? string.Empty).ToUpperInvariant();
            if (type == "ROLE") return caller.Roles.Contains(NormRole(req["CurrentApproverRole"] as string));
            string appr = (req["CurrentApproverEcode"] as string ?? string.Empty).Trim();
            if (appr.Length > 0 && string.Equals(appr, caller.Ecode, StringComparison.OrdinalIgnoreCase)) return true;
            // HR department HOD step: any one of its HODs may act (AttachAltApprovers)
            return req.TryGetValue("CurrentAltApprovers", out var alt) && alt is List<string> alts
                && alts.Contains(caller.Ecode ?? string.Empty, StringComparer.OrdinalIgnoreCase);
        }

        private static bool CanCancel(Caller caller, Dictionary<string, object?> req)
        {
            int st = Convert.ToInt32(req["StatusId"]);
            if (st != RequestStatus.Pending && st != RequestStatus.Approved) return false;
            return caller.CanSeeAll || Convert.ToString(req["CreatedBy"]) == caller.EmployeeId.ToString();
        }

        private static string DescribeApprover(Dictionary<string, object?> req)
        {
            string type = (req["CurrentApproverType"] as string ?? string.Empty).ToUpperInvariant();
            return type == "ROLE"
                ? $"role {req["CurrentApproverRole"]}"
                : $"{req["CurrentApproverName"] ?? req["CurrentApproverEcode"]} ({req["CurrentApproverEcode"]})";
        }

        // New RM must be active, not the employee, and must not report (directly or up the chain) to the employee.
        private static string? ValidateNewRm(SqlConnection conn, SqlTransaction? tx, string empEcode, string newRm)
        {
            if (string.Equals(newRm, empEcode, StringComparison.OrdinalIgnoreCase))
                return "An employee cannot report to themselves.";
            var rm = Query(conn, tx, "SELECT TOP 1 IsActive, IsDeleted, DateOfLeft FROM dbo.tblEmployee WHERE Ecode = @E ORDER BY IsActive DESC, EmployeeId DESC",
                P("@E", newRm)).FirstOrDefault();
            if (rm == null) return $"New reporting manager {newRm} not found.";
            if (!IsActiveEmployee(rm)) return $"New reporting manager {newRm} is not active (separated / absconding).";

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            string? cur = newRm;
            for (int i = 0; i < 50 && !string.IsNullOrWhiteSpace(cur) && seen.Add(cur); i++)
            {
                cur = Query(conn, tx, "SELECT TOP 1 ReportHeadEcode FROM dbo.tblEmployee WHERE Ecode = @E AND IsActive = 1",
                    P("@E", cur)).FirstOrDefault()?["ReportHeadEcode"] as string;
                cur = cur?.Trim();
                if (!string.IsNullOrEmpty(cur) && string.Equals(cur, empEcode, StringComparison.OrdinalIgnoreCase))
                    return $"Circular reporting: {newRm} reports (directly or indirectly) to {empEcode}.";
            }
            return null;
        }

        private static class SeatAllot
        {
            public const string Allotted = "ALLOTTED";
            public const string Excess = "EXCESS";
            public const string NotRequired = "NOT REQUIRED";
        }

        private static bool HasSeatAllotColumns(SqlConnection conn, SqlTransaction? tx) =>
            Scalar(conn, tx, "SELECT COL_LENGTH('dbo.tblEmployeeMovementRequest', 'SeatAssignmentId')") is not (null or DBNull);

        // Latest BGTSEATAssignment seat of an employee at a store (null when none is recorded).
        private static string? CurrentSeatNo(SqlConnection conn, SqlTransaction? tx, string ecode, string? stCode) =>
            string.IsNullOrWhiteSpace(stCode) ? null
            : Query(conn, tx, @"
SELECT TOP 1 LTRIM(RTRIM(SEAT_MAS)) AS Seat FROM dbo.BGTSEATAssignment
WHERE E_CODE = @E AND UPPER(LTRIM(RTRIM(LOC_CODE))) = UPPER(@St) AND ISNULL(LTRIM(RTRIM(SEAT_MAS)), '') <> ''
ORDER BY Id DESC", P("@E", ecode), P("@St", stCode.Trim())).FirstOrDefault()?["Seat"] as string;

        // BGT seat allotment at HR Head approval (never blocks the approval):
        //  - seat pool (store + dept + designation) unchanged, or a temporary transfer -> NOT REQUIRED
        //    (the employee keeps the current seat);
        //  - target pool has a vacant budgeted seat -> ALLOTTED: a free seat number of that pool is
        //    picked and an INSERT-only BGTSEATAssignment row (store, seat, ecode) is written;
        //  - otherwise -> EXCESS.
        // Vacant = budget seats - active employees in the pool - seats already allotted to other
        // approved-but-not-yet-applied movement requests. A seat number is free when no active
        // employee holds it (their latest BGTSEATAssignment row, at the store they are in now or
        // are approved to move to) and no other approved request has it.
        private static string AllotSeat(SqlConnection conn, SqlTransaction tx, Dictionary<string, object?> req, string by)
        {
            bool isLoc = Convert.ToBoolean(req["IsLocationChange"]), isDept = Convert.ToBoolean(req["IsDeptChange"]), isDesg = Convert.ToBoolean(req["IsDesignationChange"]);
            bool isTempLoc = isLoc && string.Equals(req["LocationTransferType"] as string, TransferTypes.Temporary, StringComparison.OrdinalIgnoreCase);
            int? fLoc = AsInt(req["FromLocationId"]), fDept = AsInt(req["FromDepartmentId"]), fDesg = AsInt(req["FromDesignationId"]);
            int tLoc = (isLoc && !isTempLoc ? AsInt(req["ToLocationId"]) : fLoc) ?? 0;   // temporary posting keeps the home seat
            int tDept = (isDept ? AsInt(req["ToDepartmentId"]) : fDept) ?? 0;
            int tDesg = (isDesg ? AsInt(req["ToDesignationId"]) : fDesg) ?? 0;
            long reqId = Convert.ToInt64(req["Id"]);
            string ecode = (req["Ecode"] as string ?? string.Empty).Trim();
            string fromSt = (req["FromStCode"] as string ?? string.Empty).Trim();

            string status, remarks;
            string? seatNo = null;
            int? assignId = null;

            Dictionary<string, object?>? seat = null;
            if (tLoc > 0 && tDept > 0 && tDesg > 0)
            {
                seat = RunSeatCheck(conn, tx, tLoc, tDept,
                    AsInt(req[isDept ? "ToSubDepartmentId1" : "FromSubDepartmentId1"]), AsInt(req[isDept ? "ToSubDepartmentId2" : "FromSubDepartmentId2"]),
                    AsInt(req[isDept ? "ToSubDepartmentId3" : "FromSubDepartmentId3"]), tDesg);
                Exec(conn, tx, "UPDATE dbo.tblEmployeeMovementRequest SET SeatCheckJson = @J WHERE Id = @R",
                    P("@J", seat == null ? null : JsonSerializer.Serialize(seat)), P("@R", reqId));
            }

            bool samePool = tLoc == fLoc && tDept == fDept && tDesg == fDesg;
            int seatBudget = seat != null && seat.TryGetValue("SeatBudget", out var sb) && sb != null ? Convert.ToInt32(sb) : 0;
            bool exempt = seat != null && seatBudget == 0 && seat.TryGetValue("IsAvailable", out var ia) && ia is bool iab && iab;

            if (isTempLoc && !isDept && !isDesg)
            {
                status = SeatAllot.NotRequired;
                seatNo = CurrentSeatNo(conn, tx, ecode, fromSt);
                remarks = "Temporary transfer -- the employee keeps the home seat.";
            }
            else if (tLoc <= 0 || tDept <= 0 || tDesg <= 0)
            {
                status = SeatAllot.Excess;
                remarks = "Store / department / designation is missing, so no BGT seat could be allotted.";
            }
            else if (samePool)
            {
                status = SeatAllot.NotRequired;
                seatNo = CurrentSeatNo(conn, tx, ecode, fromSt);
                remarks = "Same store / department / designation -- the employee keeps the current seat.";
            }
            else if (exempt)
            {
                status = SeatAllot.NotRequired;
                remarks = (seat!["Message"] as string ?? "Store is exempt from the BGT budget.").Trim();
            }
            else
            {
                var pick = Query(conn, tx, @"
DECLARE @St NVARCHAR(50) = (SELECT TOP 1 UPPER(LTRIM(RTRIM(STCode))) FROM dbo.tblLocation WHERE LocationId = @L);
DECLARE @DStr VARCHAR(50) = CAST(@D AS VARCHAR(50)), @GStr VARCHAR(50) = CAST(@G AS VARCHAR(50));

DECLARE @Pool TABLE (Seat VARCHAR(50) PRIMARY KEY);
INSERT INTO @Pool (Seat)
SELECT DISTINCT LTRIM(RTRIM(SEAT_MASTER_NO)) FROM dbo.BGTSEATMaster
WHERE ISNULL(ACTIVE, 1) = 1 AND UPPER(LTRIM(RTRIM(LOC_CODE))) = @St AND DEPT_SNO = @DStr AND DESG_SNO = @GStr
  AND ISNULL(LTRIM(RTRIM(SEAT_MASTER_NO)), '') <> '';

DECLARE @Budget INT = (SELECT COUNT(*) FROM dbo.BGTSEATMaster
                       WHERE ISNULL(ACTIVE, 1) = 1 AND UPPER(LTRIM(RTRIM(LOC_CODE))) = @St AND DEPT_SNO = @DStr AND DESG_SNO = @GStr);
DECLARE @Occupied INT = (SELECT COUNT(*) FROM dbo.tblEmployee e
                         JOIN dbo.tblLocation l ON l.LocationId = e.LocationId
                         WHERE e.IsActive = 1 AND ISNULL(e.IsDeleted, 0) = 0 AND e.Ecode <> @E
                           AND UPPER(LTRIM(RTRIM(l.STCode))) = @St AND e.DepartmentId = @D AND e.DesignationId = @G);
DECLARE @InFlight INT = (SELECT COUNT(*) FROM dbo.tblEmployeeMovementRequest m
                         WHERE m.Id <> @R AND m.StatusId = 1 AND m.SeatAllotStatus = 'ALLOTTED'
                           AND m.SeatAllotNo IN (SELECT Seat FROM @Pool));

SELECT @St AS StCode, @Budget AS Budget, @Occupied AS Occupied, @InFlight AS InFlight,
       (SELECT TOP 1 p.Seat FROM @Pool p
        WHERE NOT EXISTS (SELECT 1 FROM dbo.tblEmployeeMovementRequest m
                          WHERE m.Id <> @R AND m.StatusId = 1 AND m.SeatAllotStatus = 'ALLOTTED' AND m.SeatAllotNo = p.Seat)
          AND NOT EXISTS (
                SELECT 1
                FROM (SELECT a.E_CODE, LTRIM(RTRIM(a.SEAT_MAS)) AS SeatNo, UPPER(LTRIM(RTRIM(a.LOC_CODE))) AS LocCode,
                             ROW_NUMBER() OVER (PARTITION BY a.E_CODE ORDER BY a.Id DESC) AS rn
                      FROM dbo.BGTSEATAssignment a WHERE a.E_CODE IS NOT NULL) a
                JOIN dbo.tblEmployee x ON x.Ecode = a.E_CODE AND x.IsActive = 1 AND ISNULL(x.IsDeleted, 0) = 0
                LEFT JOIN dbo.tblLocation xl ON xl.LocationId = x.LocationId
                WHERE a.rn = 1 AND a.SeatNo = p.Seat AND a.E_CODE <> @E
                  AND (UPPER(LTRIM(RTRIM(xl.STCode))) = a.LocCode
                       OR EXISTS (SELECT 1 FROM dbo.tblEmployeeMovementRequest m2
                                  WHERE m2.Ecode = a.E_CODE AND m2.StatusId = 1 AND m2.SeatAllotNo = a.SeatNo)))
        ORDER BY p.Seat) AS FreeSeat;",
                    P("@L", tLoc), P("@D", tDept), P("@G", tDesg), P("@E", ecode), P("@R", reqId)).First();

                string st = pick["StCode"] as string ?? string.Empty;
                int budget = Convert.ToInt32(pick["Budget"]), occupied = Convert.ToInt32(pick["Occupied"]), inFlight = Convert.ToInt32(pick["InFlight"]);
                string? free = pick["FreeSeat"] as string;
                string numbers = $"budget {budget}, occupied {occupied}" + (inFlight > 0 ? $", allotted to other approved moves {inFlight}" : "");

                if (budget - occupied - inFlight > 0 && !string.IsNullOrEmpty(free))
                {
                    seatNo = free;
                    assignId = Convert.ToInt32(Scalar(conn, tx,
                        "INSERT INTO dbo.BGTSEATAssignment (LOC_CODE, SEAT_MAS, E_CODE) OUTPUT INSERTED.Id VALUES (@St, @Seat, @E)",
                        P("@St", st), P("@Seat", free), P("@E", ecode)));
                    status = SeatAllot.Allotted;
                    remarks = $"Vacant seat allotted at {st} ({numbers}).";
                }
                else
                {
                    status = SeatAllot.Excess;
                    remarks = budget == 0
                        ? $"No BGT seat is budgeted at {st} for this department / designation -- employee is in Excess."
                        : budget - occupied - inFlight > 0
                            ? $"Seats look vacant by count but every seat number at {st} is held ({numbers}) -- employee is in Excess."
                            : $"No vacant BGT seat at {st} ({numbers}) -- employee is in Excess.";
                }
            }

            Exec(conn, tx, @"
UPDATE dbo.tblEmployeeMovementRequest
SET SeatAllotStatus = @S, SeatAllotNo = @No, SeatAllotOn = GETDATE(), SeatAllotBy = @By,
    SeatAllotRemarks = @Rem, SeatAssignmentId = @A
WHERE Id = @R", P("@S", status), P("@No", seatNo), P("@By", by), P("@Rem", remarks), P("@A", assignId), P("@R", reqId));

            return status switch
            {
                SeatAllot.Allotted => $"BGT seat {seatNo} allotted.",
                SeatAllot.Excess => "No vacant BGT seat -- employee marked Excess.",
                _ => "BGT seat: not required (" + remarks.TrimEnd('.') + ")."
            };
        }

        // BGT rule for every movement type:
        //  - seat pool (store + dept + designation) changes -> the target needs a vacant budgeted seat;
        //  - pool unchanged (RM-only / sub-dept-only) -> the employee's own seat must be within budget,
        //    i.e. not an EXCESS seat (they are already counted in Occupied, so Vacancy >= 0).
        private static (Dictionary<string, object?>? seat, bool ok, string message) EvaluateSeat(SqlConnection conn, SqlTransaction? tx,
            int? fLoc, int? fDept, int? fDesg, int tLoc, int tDept, int tDesg, int? sd1, int? sd2, int? sd3)
        {
            if (tLoc <= 0 || tDept <= 0 || tDesg <= 0)
                return (null, false, "Store / department / designation is missing, so the BGT seat cannot be checked.");

            bool samePool = tLoc == fLoc && tDept == fDept && tDesg == fDesg;
            var seat = RunSeatCheck(conn, tx, tLoc, tDept, sd1, sd2, sd3, tDesg);
            if (seat == null) return (null, false, "No BGT Seat Master entry found for this store / department / designation.");

            bool available = seat.TryGetValue("IsAvailable", out var a) && a is bool b && b;
            int vacancy = seat.TryGetValue("Vacancy", out var v) && v != null ? Convert.ToInt32(v) : 0;
            bool ok = samePool ? (available || vacancy >= 0) : available;
            if (ok) return (seat, true, string.Empty);

            string detail = seat["Message"] as string ?? string.Empty;
            string msg = samePool
                ? $"The employee's current seat is outside the BGT budget (budget {seat["SeatBudget"]}, occupied {seat["Occupied"]})."
                : $"No vacant budgeted seat at the target store / department / designation (budget {seat["SeatBudget"]}, occupied {seat["Occupied"]}).";
            return (seat, false, (msg + " " + detail).Trim());
        }

        // Existing hiring gate: dbo.usp_CheckCandidateSeatAvailability (pooled store + dept + designation).
        private static Dictionary<string, object?>? RunSeatCheck(SqlConnection conn, SqlTransaction? tx, int loc, int dept, int? sd1, int? sd2, int? sd3, int desg)
        {
            using var cmd = conn.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = "dbo.usp_CheckCandidateSeatAvailability";
            cmd.CommandType = CommandType.StoredProcedure;
            cmd.Parameters.AddRange(new[]
            {
                P("@LocationId", loc), P("@DepartmentId", dept),
                new SqlParameter("@SubDepartmentId1", SqlDbType.Int) { Value = (object?)sd1 ?? DBNull.Value },
                new SqlParameter("@SubDepartmentId2", SqlDbType.Int) { Value = (object?)sd2 ?? DBNull.Value },
                new SqlParameter("@SubDepartmentId3", SqlDbType.Int) { Value = (object?)sd3 ?? DBNull.Value },
                P("@DesignationId", desg),
                new SqlParameter("@Salary", SqlDbType.Decimal) { Value = DBNull.Value },
                new SqlParameter("@ExcludeCandidateId", SqlDbType.BigInt) { Value = DBNull.Value },
            });
            using var rd = cmd.ExecuteReader();
            return ReadRows(rd).FirstOrDefault();
        }

        // ---------------------------------------------------------------- loaders

        private static Dictionary<string, object?>? LoadEmployee(SqlConnection conn, SqlTransaction? tx, string ecode) =>
            Query(conn, tx, @"
SELECT TOP 1 e.EmployeeId, e.Ecode, e.[FULL NAME] AS FullName, e.IsActive, e.IsDeleted, e.DateOfLeft,
       e.LocationId, l.LocationName, l.STCode,
       e.DepartmentId, d.DepartmentName,
       e.SubDepartmentId1, s1.SubDepartmentName AS SubDepartment1Name,
       e.SubDepartmentId2, s2.SubDepartmentName AS SubDepartment2Name,
       e.SubDepartmentId3, s3.SubDepartmentName AS SubDepartment3Name,
       e.DesignationId, g.DesignationName,
       e.ReportHeadEcode, rm.FullName AS ReportHeadName
FROM dbo.tblEmployee e
LEFT JOIN dbo.tblLocation l       ON l.LocationId = e.LocationId
LEFT JOIN dbo.tblDepartment d     ON d.DepartmentId = e.DepartmentId
LEFT JOIN dbo.tblSubDepartment s1 ON s1.SubDepartmentId = e.SubDepartmentId1
LEFT JOIN dbo.tblSubDepartment s2 ON s2.SubDepartmentId = e.SubDepartmentId2
LEFT JOIN dbo.tblSubDepartment s3 ON s3.SubDepartmentId = e.SubDepartmentId3
LEFT JOIN dbo.tblDesignation g    ON g.DesignationId = e.DesignationId
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName FROM dbo.tblEmployee x WHERE x.Ecode = e.ReportHeadEcode ORDER BY x.IsActive DESC) rm
WHERE e.Ecode = @E
ORDER BY e.IsActive DESC, e.EmployeeId DESC", P("@E", ecode)).FirstOrDefault();

        // Request row with display names + its current (pending) step.
        private const string RequestSelect = @"
SELECT r.*, e.[FULL NAME] AS EmployeeName,
       ecl.STCode AS CurrentStCode, ecl.LocationName AS CurrentLocationName,
       fl.LocationName AS FromLocationName, fl.STCode AS FromStCode, tl.LocationName AS ToLocationName, tl.STCode AS ToStCode,
       fd.DepartmentName AS FromDepartmentName, td.DepartmentName AS ToDepartmentName,
       fs1.SubDepartmentName AS FromSubDepartment1Name, ts1.SubDepartmentName AS ToSubDepartment1Name,
       fs2.SubDepartmentName AS FromSubDepartment2Name, ts2.SubDepartmentName AS ToSubDepartment2Name,
       fs3.SubDepartmentName AS FromSubDepartment3Name, ts3.SubDepartmentName AS ToSubDepartment3Name,
       fg.DesignationName AS FromDesignationName, tg.DesignationName AS ToDesignationName,
       frm.FullName AS FromReportHeadName, trm.FullName AS ToReportHeadName,
       cb.FullName AS CreatedByName, cb.Ecode AS CreatedByEcode,
       cs.Id AS CurrentStepId, cs.StepCode AS CurrentStepCode, cs.StepName AS CurrentStepName,
       cs.ApproverType AS CurrentApproverType, cs.ApproverRole AS CurrentApproverRole, cs.ApproverEcode AS CurrentApproverEcode,
       ca.FullName AS CurrentApproverName
FROM dbo.tblEmployeeMovementRequest r
JOIN dbo.tblEmployee e             ON e.EmployeeId = r.EmployeeId
LEFT JOIN dbo.tblLocation ecl      ON ecl.LocationId = e.LocationId
LEFT JOIN dbo.tblLocation fl       ON fl.LocationId = r.FromLocationId
LEFT JOIN dbo.tblLocation tl       ON tl.LocationId = r.ToLocationId
LEFT JOIN dbo.tblDepartment fd     ON fd.DepartmentId = r.FromDepartmentId
LEFT JOIN dbo.tblDepartment td     ON td.DepartmentId = r.ToDepartmentId
LEFT JOIN dbo.tblSubDepartment fs1 ON fs1.SubDepartmentId = r.FromSubDepartmentId1
LEFT JOIN dbo.tblSubDepartment ts1 ON ts1.SubDepartmentId = r.ToSubDepartmentId1
LEFT JOIN dbo.tblSubDepartment fs2 ON fs2.SubDepartmentId = r.FromSubDepartmentId2
LEFT JOIN dbo.tblSubDepartment ts2 ON ts2.SubDepartmentId = r.ToSubDepartmentId2
LEFT JOIN dbo.tblSubDepartment fs3 ON fs3.SubDepartmentId = r.FromSubDepartmentId3
LEFT JOIN dbo.tblSubDepartment ts3 ON ts3.SubDepartmentId = r.ToSubDepartmentId3
LEFT JOIN dbo.tblDesignation fg    ON fg.DesignationId = r.FromDesignationId
LEFT JOIN dbo.tblDesignation tg    ON tg.DesignationId = r.ToDesignationId
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName FROM dbo.tblEmployee x WHERE x.Ecode = r.FromReportHeadEcode ORDER BY x.IsActive DESC) frm
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName FROM dbo.tblEmployee x WHERE x.Ecode = r.ToReportHeadEcode ORDER BY x.IsActive DESC) trm
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName, x.Ecode FROM dbo.tblEmployee x WHERE CAST(x.EmployeeId AS varchar(30)) = r.CreatedBy) cb
OUTER APPLY (SELECT TOP 1 s.* FROM dbo.tblEmployeeMovementStep s WHERE s.RequestId = r.Id AND s.StatusId = 4 ORDER BY s.StepNo) cs
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName FROM dbo.tblEmployee x WHERE x.Ecode = cs.ApproverEcode ORDER BY x.IsActive DESC) ca";

        private static Dictionary<string, object?>? LoadRequest(SqlConnection conn, SqlTransaction? tx, long id)
        {
            var req = Query(conn, tx, RequestSelect + " WHERE r.Id = @Id", P("@Id", id)).FirstOrDefault();
            if (req != null) AttachAltApprovers(conn, tx, new[] { req });
            return req;
        }

        // Every list row gets its approval steps (one query for the whole list) so the page can show
        // each level's status / approver / remarks as columns.
        private static void AttachSteps(SqlConnection conn, List<Dictionary<string, object?>> rows)
        {
            if (rows.Count == 0) return;
            var steps = Query(conn, null, @"
SELECT s.RequestId, s.StepNo, s.StepCode, s.StepName, s.ApproverEcode, a.FullName AS ApproverName,
       s.StatusId, s.ActionBy, s.ActionByName, s.ActionOn, s.Remarks
FROM dbo.tblEmployeeMovementStep s
JOIN (SELECT CAST(value AS bigint) AS Id FROM STRING_SPLIT(@Ids, ',')) ids ON ids.Id = s.RequestId
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName FROM dbo.tblEmployee x WHERE x.Ecode = s.ApproverEcode ORDER BY x.IsActive DESC) a
ORDER BY s.RequestId, s.StepNo", P("@Ids", string.Join(",", rows.Select(r => Convert.ToInt64(r["Id"])))));
            var byReq = steps.GroupBy(s => Convert.ToInt64(s["RequestId"])).ToDictionary(g => g.Key, g => g.ToList());
            foreach (var r in rows)
                r["steps"] = byReq.TryGetValue(Convert.ToInt64(r["Id"]), out var list) ? list : new List<Dictionary<string, object?>>();
        }

        private static List<Dictionary<string, object?>> LoadSteps(SqlConnection conn, SqlTransaction? tx, long id) =>
            Query(conn, tx, @"
SELECT s.Id, s.StepNo, s.StepCode, s.StepName, s.ApproverType, s.ApproverRole, s.ApproverEcode, a.FullName AS ApproverName,
       s.StatusId, s.ActionBy, s.ActionByName, s.ActionOn, s.Remarks, s.ChecklistJson
FROM dbo.tblEmployeeMovementStep s
OUTER APPLY (SELECT TOP 1 x.[FULL NAME] AS FullName FROM dbo.tblEmployee x WHERE x.Ecode = s.ApproverEcode ORDER BY x.IsActive DESC) a
WHERE s.RequestId = @R ORDER BY s.StepNo", P("@R", id));

        // ---------------------------------------------------------------- ado helpers

        private static SqlParameter P(string name, object? value) => new(name, value ?? DBNull.Value);

        private static int? AsInt(object? v) => v == null || v is DBNull ? null : Convert.ToInt32(v);

        private static List<Dictionary<string, object?>> ReadRows(SqlDataReader rd)
        {
            var list = new List<Dictionary<string, object?>>();
            while (rd.Read())
            {
                var row = new Dictionary<string, object?>(StringComparer.OrdinalIgnoreCase);
                for (int i = 0; i < rd.FieldCount; i++)
                {
                    var v = rd.GetValue(i);
                    row[rd.GetName(i)] = v is DBNull ? null : v is string s ? s.Trim() : v;
                }
                list.Add(row);
            }
            return list;
        }

        private static List<Dictionary<string, object?>> Query(SqlConnection conn, SqlTransaction? tx, string sql, params SqlParameter[] ps)
        {
            using var cmd = conn.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = sql;
            cmd.CommandTimeout = 120;
            if (ps != null) cmd.Parameters.AddRange(ps);
            using var rd = cmd.ExecuteReader();
            return ReadRows(rd);
        }

        private static object? Scalar(SqlConnection conn, SqlTransaction? tx, string sql, params SqlParameter[] ps)
        {
            using var cmd = conn.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = sql;
            cmd.Parameters.AddRange(ps);
            return cmd.ExecuteScalar();
        }

        private static int Exec(SqlConnection conn, SqlTransaction? tx, string sql, params SqlParameter[] ps)
        {
            using var cmd = conn.CreateCommand();
            cmd.Transaction = tx;
            cmd.CommandText = sql;
            cmd.Parameters.AddRange(ps);
            return cmd.ExecuteNonQuery();
        }
    }
}
