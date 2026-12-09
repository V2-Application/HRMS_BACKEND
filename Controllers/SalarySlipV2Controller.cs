using ClosedXML.Excel;
using HRMSAPI.DTO;
using HRMSAPI.Extension;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using System.Data;
using System.Globalization;
using System.Text.RegularExpressions;

namespace HRMSAPI.Controllers
{
    /// <summary>
    /// Salary Slips V2 (/salary-slips-v2).
    ///
    /// A separate salary-slip module whose data comes ONLY from dbo.tblSalarySlipData,
    /// filled month by month by the Excel uploader below. The existing Salary Slips page
    /// (EmployeeController.GetSalaryDetailsByEcode_Web -> sp_GetEmployeeSalarySlipDetailsnew
    /// -> EmpAttendanceViewSnapshot) is not touched.
    ///
    /// The slip endpoint returns the same EmployeeSalarySlip DTO as the old one, so the
    /// frontend renders it with the same layout.
    ///
    /// Access (every action needs a login):
    ///   - slip: the /salary-slips-v2 page (RBAC). A user sees only their OWN slip
    ///     unless their role is in ViewAnyRoles (the old endpoint never checked this;
    ///     the old page only hid the picker).
    ///   - upload / template / months: the /salary-slips-v2-upload page (RBAC), so who
    ///     may upload is managed from the RBAC Panel like any other page.
    ///
    /// Self-contained ADO.NET, same as CandidateRegistrationController (no EF changes).
    /// Tables: DatabaseScripts/Create_tblSalarySlipData_20261007.sql,
    /// menu: DatabaseScripts/Add_SalarySlipV2Upload_Menu_20261007.sql.
    /// </summary>
    [ApiController]
    [Route("api/[controller]")]
    [Authorize]
    public class SalarySlipV2Controller : ControllerBase
    {
        private const string SlipPage = "/salary-slips-v2";
        private const string UploadPage = "/salary-slips-v2-upload";

        // Same roles the page shows the employee picker to.
        private static readonly HashSet<string> ViewAnyRoles =
            new(StringComparer.OrdinalIgnoreCase) { "Master", "HR", "IT Superadmin", "SuperAdmin" };

        private static readonly Regex MonthRx = new(@"^(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)-\d{2}$",
                                                    RegexOptions.IgnoreCase | RegexOptions.Compiled);

        private readonly IConfiguration _config;

        public SalarySlipV2Controller(IConfiguration config)
        {
            _config = config;
        }

        private async Task<SqlConnection> OpenAsync()
        {
            var c = new SqlConnection(_config.GetConnectionString("DefaultConnection"));
            await c.OpenAsync();
            return c;
        }

        // ------------------------------------------------------------------
        // Column definitions: DB column, template header, kind, extra header
        // aliases. One list drives the table insert, the Excel parser and the
        // template, so they cannot drift apart. Aliases accept the old
        // DTO / snapshot column names too, so an export of the existing data
        // can be uploaded as-is.
        // ------------------------------------------------------------------
        private enum Kind { Text, Date, Money }

        private sealed record Col(string Db, string Header, Kind Kind, int MaxLen = 0, params string[] Aliases);

        private static readonly Col[] Cols =
        {
            new("Ecode",                  "Ecode",                    Kind.Text, 20,  "ECode", "E.CODE", "E Code", "Employee Code", "Emp Code"),
            new("EmployeeName",           "Employee Name",            Kind.Text, 200, "Name", "FULL NAME"),
            new("Designation",            "Designation",              Kind.Text, 200),
            new("Department",             "Department",               Kind.Text, 200),
            new("LocationName",           "Location",                 Kind.Text, 200, "Location Name"),
            new("DateofJoining",          "Date of Joining",          Kind.Date, 0,   "DOJ", "JOINING DATE"),
            new("BankName",               "Bank Name",                Kind.Text, 200),
            new("BankAccountNo",          "Bank Account No",          Kind.Text, 50,  "A/C NO", "AC NO", "Account No"),
            new("IfscCode",               "IFSC Code",                Kind.Text, 20,  "BANK IFSC CODE", "IFSC"),
            new("PAN_NO",                 "PAN No",                   Kind.Text, 20,  "PAN"),
            new("UniversalAccountNumber", "UAN No",                   Kind.Text, 30,  "UAN", "Universal Account Number"),
            new("EsicNo",                 "ESIC No",                  Kind.Text, 30,  "ESICNO"),
            new("PF_Number",              "PF No",                    Kind.Text, 50,  "P.F. No.", "PF Number"),
            new("Payble_Days",            "Payable Days",             Kind.Money, 0,  "paybledays", "NoofDays", "No of Days", "Present Days"),

            new("BasicSalaryBud",         "Basic (CTC)",              Kind.Money, 0,  "BasicSalary(Bud.)"),
            new("BasicSalary",            "Basic",                    Kind.Money, 0,  "BasicSalary(Actual)", "Basic Pay", "Basic Salary"),
            new("CCABud",                 "CCA (CTC)",                Kind.Money, 0,  "CCA(Bud.)"),
            new("CCA",                    "CCA",                      Kind.Money, 0,  "CCA(Actual)", "C.C.A"),
            new("DABud",                  "DA (CTC)",                 Kind.Money, 0,  "DA(Bud.)"),
            new("DA",                     "DA",                       Kind.Money, 0,  "DA(Actual)", "D.A"),
            new("HRABud",                 "HRA (CTC)",                Kind.Money, 0,  "HRA(Bud.)"),
            new("HRA",                    "HRA",                      Kind.Money, 0,  "HRA(Actual)", "H.R.A."),
            new("SpecialAllowanceBud",    "Special Allowance (CTC)",  Kind.Money, 0,  "SpecialAllowance(Bud.)"),
            new("SpecialAllowance",       "Special Allowance",        Kind.Money, 0,  "SpecialAllowance(Actual)"),
            new("Incentive",              "Incentive",                Kind.Money, 0),
            new("ExtraAllowance",         "Extra Allowance",          Kind.Money, 0,  "ExtraDayAllowance", "Extra Days Allowance"),
            // added 09-Oct-2026 (DatabaseScripts/Add_SalarySlipData_ExtraEarnings_20261009.sql)
            new("Arrear",                 "Arrears",                  Kind.Money, 0,  "ARREAR", "ARRERS", "Arrear Amount", "Arrears Amount"),
            new("Overtime",               "Overtime",                 Kind.Money, 0,  "OT", "Over Time", "Overtime Amount"),
            new("FoodingAllowance",       "Fooding Allowance",        Kind.Money, 0,  "Fooding_Allowance", "Food Allowance", "FOODING ALL", "Fooding Allow"),
            // the EARNINGS head; the reimbursement "Mobile Bill" below is a different column
            new("MobileBillAllowance",    "Mobile Bill (Earning)",    Kind.Money, 0,  "Mobile_Bill_Addon", "Mobile Bill Addon", "Mobile Bill Allowance"),
            new("GrossEarningsCTCRef",    "Gross Earnings (CTC)",     Kind.Money, 0),
            new("GrossEarningsAmount",    "Gross Earnings",           Kind.Money, 0),

            new("EPF",                    "EPF",                      Kind.Money, 0,  "PF(Employee)", "PF", "E.P.F."),
            new("ESIC",                   "ESIC",                     Kind.Money, 0,  "ESIC(Employee)", "ESI"),
            new("TDS",                    "TDS",                      Kind.Money, 0),
            new("PTax",                   "PTax",                     Kind.Money, 0,  "P-TAX", "Professional Tax"),
            new("Loan",                   "Loan",                     Kind.Money, 0),
            new("CashShort",              "Cash Short",               Kind.Money, 0),
            new("DieselDeduction",        "Diesel Deduction",         Kind.Money, 0,  "Diesel"),
            new("Penality",               "Penalty Deduction",        Kind.Money, 0,  "Penalty", "Penality Deduction"),
            new("Lwf",                    "LWF",                      Kind.Money, 0,  "L.W.F"),
            new("GrossDeduction",         "Gross Deductions",         Kind.Money, 0,  "TotalDeductions", "Total Deduction"),
            new("GrossNetPay",            "Gross Pay",                Kind.Money, 0),

            new("Fuel_and_Maintenance",   "Fuel & Maintenance",       Kind.Money, 0,  "Fuel and Maintenance(Actual)", "Fuel and Maintenance"),
            new("Books_and_Periodicals",  "Books & Periodicals",      Kind.Money, 0,  "Books and Periodicals(Actual)", "Books and Periodicals"),
            new("Professional_Attire",    "Professional Attire",      Kind.Money, 0,  "Professional Attire(Actual)"),
            new("Driver_Wages",           "Driver Wages",             Kind.Money, 0,  "Driver Wages(Actual)"),
            new("Mobile_Bill",            "Mobile Bill",              Kind.Money, 0,  "Mobile Bill(Actual)"),
            new("Meal_Voucher",           "Meal Voucher",             Kind.Money, 0,  "Meal Voucher(Actual)"),
            new("FinalGrossEarnings_Netpay", "Net Pay",               Kind.Money, 0,  "Monthly Gross CTC(Actual After Deduction AND AddONS)"),

            new("EC_PF",                  "Employer PF",              Kind.Money, 0,  "PF(Employeer)", "PF(Employer)"),
            new("E_VPF",                  "Employee VPF",             Kind.Money, 0,  "VPF"),
            new("EC_EPS",                 "Employee EPS",             Kind.Money, 0,  "EPS"),
            new("ERC_PF",                 "Employer ESIC",            Kind.Money, 0,  "ESIC(Employeer)", "ESIC(Employer)"),

            new("CompoOffUsed",           "Comp Off Taken",           Kind.Money, 0),
            new("CompoOffBalance",        "Comp Off Balance",         Kind.Money, 0),
            new("EarnedLeaveUsed",        "EL Taken",                 Kind.Money, 0),
            new("EarnedLeaveBalance",     "EL Balance",               Kind.Money, 0),
            new("CasualLeaveUsed",        "CL Taken",                 Kind.Money, 0),
            new("CasualLeaveBalance",     "CL Balance",               Kind.Money, 0),
        };

        // "Basic (CTC)" -> "basicctc"; "BasicSalary(Bud.)" -> "basicsalarybud"
        private static string Norm(string s) => Regex.Replace((s ?? "").ToLowerInvariant(), "[^a-z0-9]", "");

        private static readonly Dictionary<string, Col> HeaderLookup = BuildHeaderLookup();

        private static Dictionary<string, Col> BuildHeaderLookup()
        {
            var d = new Dictionary<string, Col>();
            foreach (var c in Cols)
                foreach (var name in new[] { c.Header, c.Db }.Concat(c.Aliases))
                    d.TryAdd(Norm(name), c);
            return d;
        }

        // ------------------------------------------------------------------
        // Caller identity: ecode + role from the DB (the JWT has no ecode claim).
        // ------------------------------------------------------------------
        private async Task<(long? empId, string? ecode, string? role)> CallerAsync(SqlConnection conn)
        {
            var raw = User.FindFirst("EmployeeId")?.Value;
            if (!long.TryParse(raw, out var empId)) return (null, null, null);

            await using var cmd = new SqlCommand(@"
SELECT TOP 1 e.Ecode, r.RoleName
FROM dbo.tblEmployee e
LEFT JOIN dbo.tblEmployeeRole er ON er.EmployeeId = e.EmployeeId
LEFT JOIN dbo.tblRole r          ON r.RoleId = er.RoleId
WHERE e.EmployeeId = @id;", conn);
            cmd.Parameters.Add(new SqlParameter("@id", SqlDbType.BigInt) { Value = empId });
            await using var r = await cmd.ExecuteReaderAsync();
            if (!await r.ReadAsync()) return (empId, null, null);
            return (empId,
                    r.IsDBNull(0) ? null : r.GetString(0).Trim(),
                    r.IsDBNull(1) ? null : r.GetString(1).Trim());
        }

        // ------------------------------------------------------------------
        // Explicit RBAC grant, NO admin bypass.
        // [RequirePageAccess] lets Master / SuperAdmin / IT Superadmin into every
        // page regardless of RBAC. Salary data is stricter: the caller's role must
        // have this page's SubModule ticked (and its Module ticked) in the RBAC
        // Panel. Today that is IT Superadmin only; ticking another role in the
        // panel grants it without a code change.
        // ------------------------------------------------------------------
        private async Task<IActionResult?> DenyUnlessGrantedAsync(SqlConnection conn, string route)
        {
            var raw = User.FindFirst("EmployeeId")?.Value;
            if (!long.TryParse(raw, out var empId))
                return Unauthorized(new { status = false, message = "Invalid or missing authentication." });

            await using var cmd = new SqlCommand(@"
SELECT CASE WHEN EXISTS (
    SELECT 1
    FROM dbo.tblEmployeeRole er
    JOIN dbo.tblPageRouteMap pr ON pr.RoutePath = @route AND ISNULL(pr.IsActive, 0) = 1
    JOIN dbo.RBACNode sub ON sub.RoleId = er.RoleId AND sub.NodeType = 'SubModule'
                         AND sub.RefId = pr.SubModuleId AND sub.IsChecked = 1
    JOIN dbo.RBACNode mo  ON mo.Id = sub.ParentNodeId AND mo.IsChecked = 1
    WHERE er.EmployeeId = @emp
) THEN 1 ELSE 0 END;", conn);
            cmd.Parameters.Add(new SqlParameter("@route", SqlDbType.NVarChar, 200) { Value = route });
            cmd.Parameters.Add(new SqlParameter("@emp", SqlDbType.BigInt) { Value = empId });
            var granted = Convert.ToInt32(await cmd.ExecuteScalarAsync()) == 1;

            return granted ? null : StatusCode(403, new
            {
                status = false,
                message = "You do not have access to this page. Ask IT to grant it in the RBAC Panel.",
                routePath = route,
            });
        }

        private static bool TryParseMonth(string? month, out string key, out DateTime start)
        {
            key = ""; start = default;
            month = (month ?? "").Trim();
            if (!MonthRx.IsMatch(month)) return false;
            // normalise case: "sep-26" -> "Sep-26"
            key = char.ToUpperInvariant(month[0]) + month.Substring(1, 2).ToLowerInvariant() + month.Substring(3);
            return DateTime.TryParseExact("01-" + key, "dd-MMM-yy", CultureInfo.InvariantCulture, DateTimeStyles.None, out start);
        }

        // ==================================================================
        // GET api/SalarySlipV2/slip?ecode=V41797&month=Sep-26
        // Same response shape as api/Employee/GetSalaryDetailsByEcode_Web.
        // ==================================================================
        [HttpGet("slip")]
        [RequirePageAccess(SlipPage)]
        public async Task<IActionResult> GetSlip([FromQuery] string ecode, [FromQuery] string month)
        {
            var wanted = (ecode ?? "").Trim().ToUpperInvariant();
            if (wanted.Length == 0 || !(wanted.StartsWith("V") || wanted.StartsWith("E")))
                return BadRequest(new { message = $"Salary slip is not applicable for Ecode '{ecode}'." });
            if (!TryParseMonth(month, out var monthKey, out _))
                return BadRequest(new { message = "Month must look like 'Sep-26'." });

            try
            {
                await using var conn = await OpenAsync();
                if (await DenyUnlessGrantedAsync(conn, SlipPage) is { } deny) return deny;
                var (_, myEcode, role) = await CallerAsync(conn);

                var isSelf = string.Equals(myEcode, wanted, StringComparison.OrdinalIgnoreCase);
                if (!isSelf && (role == null || !ViewAnyRoles.Contains(role)))
                    return StatusCode(403, new { message = "You can only view your own salary slip." });

                await using var cmd = new SqlCommand(@"
SELECT  s.*, EmployeeId = e.EmployeeId
FROM    dbo.tblSalarySlipData s
LEFT JOIN dbo.tblEmployee e ON e.Ecode = s.Ecode
WHERE   s.Ecode = @ecode AND s.SlipMonth = @month;", conn);
                cmd.Parameters.Add(new SqlParameter("@ecode", SqlDbType.VarChar, 20) { Value = wanted });
                cmd.Parameters.Add(new SqlParameter("@month", SqlDbType.VarChar, 10) { Value = monthKey });

                await using var r = await cmd.ExecuteReaderAsync();
                if (!await r.ReadAsync())
                    return NotFound(new { message = $"Salary slip for {monthKey} has not been uploaded yet." });

                string? S(string c) => r[c] is DBNull ? null : Convert.ToString(r[c], CultureInfo.InvariantCulture)?.Trim();
                decimal? D(string c) => r[c] is DBNull ? null : Convert.ToDecimal(r[c]);
                // fields the DTO (and the old proc) carry as strings
                string DS(string c) => (D(c) ?? 0m).ToString("0.00", CultureInfo.InvariantCulture);

                var slip = new EmployeeSalarySlip
                {
                    ECode = S("Ecode") ?? wanted,
                    EmployeeId = r["EmployeeId"] is DBNull ? 0 : Convert.ToInt64(r["EmployeeId"]),
                    EmployeeName = S("EmployeeName") ?? "",
                    Designation = S("Designation") ?? "",
                    DateofJoining = r["DateofJoining"] is DBNull ? null : Convert.ToDateTime(r["DateofJoining"]),
                    LocationName = S("LocationName") ?? "",
                    Department = S("Department") ?? "",
                    BankAccountNo = S("BankAccountNo") ?? "",
                    PAN_NO = S("PAN_NO") ?? "",
                    BankName = S("BankName") ?? "",
                    NoofDays = D("Payble_Days")?.ToString("0.##", CultureInfo.InvariantCulture) ?? "",
                    IfscCode = S("IfscCode") ?? "",
                    UniversalAccountNumber = S("UniversalAccountNumber") ?? "",
                    EsicNo = S("EsicNo") ?? "",

                    BasicSalaryBud = D("BasicSalaryBud"),
                    BasicSalary = D("BasicSalary"),
                    CCABud = D("CCABud"),
                    CCA = D("CCA"),
                    DABud = D("DABud"),
                    DA = D("DA"),
                    HRABud = D("HRABud"),
                    HRA = D("HRA"),
                    Incentive = DS("Incentive"),
                    SpecialAllowanceBud = D("SpecialAllowanceBud"),
                    SpecialAllowance = D("SpecialAllowance"),
                    ExtraAllowance = D("ExtraAllowance"),
                    Arrear = D("Arrear"),
                    Overtime = D("Overtime"),
                    FoodingAllowance = D("FoodingAllowance"),
                    MobileBillAllowance = D("MobileBillAllowance"),
                    GrossEarningsCTCRef = D("GrossEarningsCTCRef"),
                    GrossEarningsAmount = D("GrossEarningsAmount"),

                    EPF = D("EPF"),
                    ESIC = D("ESIC"),
                    TDS = DS("TDS"),
                    PTax = DS("PTax"),
                    Loan = DS("Loan"),
                    CashShort = DS("CashShort"),
                    DieselDeduction = DS("DieselDeduction"),
                    Penality = DS("Penality"),
                    Lwf = DS("Lwf"),
                    GrossDeduction = D("GrossDeduction"),
                    GrossNetPay = D("GrossNetPay"),

                    Fuel_and_Maintenance = D("Fuel_and_Maintenance"),
                    Books_and_Periodicals = D("Books_and_Periodicals"),
                    Professional_Attire = D("Professional_Attire"),
                    Driver_Wages = D("Driver_Wages"),
                    Mobile_Bill = D("Mobile_Bill"),
                    Meal_Voucher = D("Meal_Voucher"),
                    GrossEarnings = D("GrossEarningsAmount"),
                    FinalGrossEarnings_Netpay = D("FinalGrossEarnings_Netpay"),

                    EC_PF = D("EC_PF"),
                    E_VPF = D("E_VPF")?.ToString("0.00", CultureInfo.InvariantCulture) ?? "",
                    EC_EPS = D("EC_EPS"),
                    ERC_PF = D("ERC_PF"),

                    Payble_Days = D("Payble_Days"),
                    EarnedLeaveBalance = D("EarnedLeaveBalance"),
                    EarnedLeaveUsed = D("EarnedLeaveUsed"),
                    CasualLeaveBalance = D("CasualLeaveBalance"),
                    CasualLeaveUsed = D("CasualLeaveUsed"),
                    CompoOffBalance = D("CompoOffBalance"),
                    CompoOffUsed = D("CompoOffUsed"),

                    MONTH = monthKey,
                    PF_Number = S("PF_Number") ?? "",
                };

                return Ok(slip);
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { message = "Failed to load salary slip.", error = ex.Message });
            }
        }

        // ==================================================================
        // GET api/SalarySlipV2/template  -> blank .xlsx with the upload headers
        // ==================================================================
        [HttpGet("template")]
        [RequirePageAccess(UploadPage)]
        public async Task<IActionResult> Template()
        {
            await using (var conn = await OpenAsync())
                if (await DenyUnlessGrantedAsync(conn, UploadPage) is { } deny) return deny;

            using var wb = new XLWorkbook();
            var ws = wb.Worksheets.Add("Salary Slip Data");
            for (int i = 0; i < Cols.Length; i++)
            {
                var cell = ws.Cell(1, i + 1);
                cell.Value = Cols[i].Header;
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml(i == 0 ? "#B91C1C" : "#1D4ED8");
                if (Cols[i].Kind == Kind.Text) ws.Column(i + 1).Style.NumberFormat.Format = "@"; // keep account numbers as text
            }
            ws.Columns().AdjustToContents();
            ws.SheetView.FreezeRows(1);

            // A filled example on its own sheet. The uploader reads only the FIRST
            // sheet, so these example rows can never be uploaded by accident.
            var sample = wb.Worksheets.Add("Sample (not uploaded)");
            var examples = new[]
            {
                // Ecode, name..PF No left blank on purpose to show "filled from Employee Master"
                new Dictionary<string, object>
                {
                    ["Ecode"] = "V12345", ["Payable Days"] = 30,
                    ["Basic (CTC)"] = 15000, ["Basic"] = 15000, ["HRA (CTC)"] = 6000, ["HRA"] = 6000,
                    ["CCA (CTC)"] = 1500, ["CCA"] = 1500, ["Special Allowance (CTC)"] = 2500, ["Special Allowance"] = 2500,
                    ["Incentive"] = 1000, ["EPF"] = 1800, ["ESIC"] = 0, ["PTax"] = 200, ["TDS"] = 0,
                    ["Employer PF"] = 1950, ["EL Taken"] = 1, ["EL Balance"] = 6, ["CL Taken"] = 0, ["CL Balance"] = 3,
                },
                new Dictionary<string, object>
                {
                    ["Ecode"] = "V67890", ["Employee Name"] = "RAHUL KUMAR", ["Designation"] = "SALES ASSOCIATE",
                    ["Department"] = "RETAIL", ["Location"] = "HN11", ["Date of Joining"] = "01-Apr-2025",
                    ["Bank Name"] = "HDFC BANK", ["Bank Account No"] = "50100123456789", ["IFSC Code"] = "HDFC0001234",
                    ["PAN No"] = "ABCDE1234F", ["UAN No"] = "101234567890", ["ESIC No"] = "1234567890",
                    ["Payable Days"] = 28.5,
                    ["Basic (CTC)"] = 10000, ["Basic"] = 9500, ["HRA (CTC)"] = 4000, ["HRA"] = 3800,
                    ["Extra Allowance"] = 500, ["Arrears"] = 1200, ["Overtime"] = 800,
                    ["Fooding Allowance"] = 600, ["Mobile Bill (Earning)"] = 299, ["EPF"] = 1140, ["ESIC"] = 103, ["PTax"] = 0, ["Loan"] = 500,
                    ["Cash Short"] = 150, ["Mobile Bill"] = 300,
                    ["Employer PF"] = 1235, ["Employer ESIC"] = 446, ["Comp Off Taken"] = 1, ["Comp Off Balance"] = 0,
                },
            };
            for (int i = 0; i < Cols.Length; i++)
            {
                var h = sample.Cell(1, i + 1);
                h.Value = Cols[i].Header;
                h.Style.Font.Bold = true;
                h.Style.Fill.BackgroundColor = XLColor.FromHtml("#E5E7EB");
                for (int r = 0; r < examples.Length; r++)
                    if (examples[r].TryGetValue(Cols[i].Header, out var v))
                        sample.Cell(r + 2, i + 1).Value = v switch
                        {
                            int n => n,
                            double d => d,
                            _ => v.ToString(),
                        };
            }
            sample.Cell(5, 1).Value = "Row 2: only Ecode + amounts - name, bank, PAN etc. come from Employee Master; totals and Net Pay are calculated.";
            sample.Cell(6, 1).Value = "Row 3: every detail given - what you type is what prints on the slip.";
            sample.Cell(7, 1).Value = "Fill the FIRST sheet ('Salary Slip Data'). This sheet is only an example and is never uploaded.";
            sample.Range(5, 1, 7, 1).Style.Font.Italic = true;
            sample.Columns().AdjustToContents();
            sample.Column(1).Width = 12;
            sample.SheetView.FreezeRows(1);

            var notes = wb.Worksheets.Add("Instructions");
            string[] lines =
            {
                "Salary Slips V2 - upload sheet",
                "",
                "1. One row per employee. Only Ecode (red) is required; every other column is optional.",
                "2. Pick the month on the upload screen - the sheet itself has no month column.",
                "3. Blank employee details (name, DOJ, bank, PAN, IFSC, UAN, ESIC, designation, department, location)",
                "   are filled from the Employee Master at upload time.",
                "4. Blank totals are calculated: Gross Earnings (CTC), Gross Earnings, Gross Deductions, Net Pay, Gross Pay.",
                "5. Uploading the same month again updates those employees; employees not in the new sheet keep their",
                "   earlier slip. Nothing is deleted. Every overwritten value is kept in the history table.",
                "6. If any row has an error (unknown ecode, text in an amount column, duplicate ecode) nothing is saved;",
                "   fix the rows listed on screen and upload again.",
            };
            for (int i = 0; i < lines.Length; i++) notes.Cell(i + 1, 1).Value = lines[i];
            notes.Cell(1, 1).Style.Font.Bold = true;
            notes.Column(1).Width = 110;

            using var ms = new MemoryStream();
            wb.SaveAs(ms);
            return File(ms.ToArray(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                        "SalarySlipV2_UploadTemplate.xlsx");
        }

        // ==================================================================
        // GET api/SalarySlipV2/months  -> what has been uploaded, per month
        // ==================================================================
        [HttpGet("months")]
        [RequirePageAccess(UploadPage)]
        public async Task<IActionResult> Months()
        {
            await using var conn = await OpenAsync();
            if (await DenyUnlessGrantedAsync(conn, UploadPage) is { } deny) return deny;

            var months = new List<object>();
            await using (var cmd = new SqlCommand(@"
SELECT  d.SlipMonth, d.MonthStart, Employees = COUNT(*),
        NetPay = SUM(ISNULL(d.FinalGrossEarnings_Netpay, 0)),
        LastUploadOn = MAX(d.UploadedOn)
FROM    dbo.tblSalarySlipData d
GROUP BY d.SlipMonth, d.MonthStart
ORDER BY d.MonthStart DESC;", conn))
            await using (var r = await cmd.ExecuteReaderAsync())
                while (await r.ReadAsync())
                    months.Add(new
                    {
                        slipMonth = r.GetString(0),
                        employees = r.GetInt32(2),
                        netPay = r.GetDecimal(3),
                        lastUploadOn = r.GetDateTime(4),
                    });

            var uploads = new List<object>();
            await using (var cmd = new SqlCommand(@"
SELECT TOP 50 SlipMonth, FileName, RowsInFile, Inserted, Updated, Unchanged, UploadedBy, IpAddress, UploadedOn
FROM dbo.tblSalarySlipUploadLog ORDER BY UploadedOn DESC;", conn))
            await using (var r = await cmd.ExecuteReaderAsync())
                while (await r.ReadAsync())
                    uploads.Add(new
                    {
                        slipMonth = r.GetString(0),
                        fileName = r.IsDBNull(1) ? null : r.GetString(1),
                        rowsInFile = r.GetInt32(2),
                        inserted = r.GetInt32(3),
                        updated = r.GetInt32(4),
                        unchanged = r.GetInt32(5),
                        uploadedBy = r.IsDBNull(6) ? null : r.GetString(6),
                        ipAddress = r.IsDBNull(7) ? null : r.GetString(7),
                        uploadedOn = r.GetDateTime(8),
                    });

            return Ok(new { status = true, months, uploads });
        }

        // ==================================================================
        // GET api/SalarySlipV2/month-data?month=Sep-26&search=&page=1&pageSize=20
        // The uploaded rows of one month for the upload page's table, paged on
        // the server (a month is ~12k employees), plus whole-month totals for
        // the summary cards. Search matches ecode / name / location / department.
        // ==================================================================
        [HttpGet("month-data")]
        [RequirePageAccess(UploadPage)]
        public async Task<IActionResult> MonthData([FromQuery] string month, [FromQuery] string? search = null,
                                                   [FromQuery] int page = 1, [FromQuery] int pageSize = 20)
        {
            if (!TryParseMonth(month, out var monthKey, out _))
                return BadRequest(new { status = false, message = "Month must look like 'Sep-26'." });
            page = Math.Max(1, page);
            pageSize = Math.Clamp(pageSize, 1, 500);
            search = string.IsNullOrWhiteSpace(search) ? null : search.Trim();

            await using var conn = await OpenAsync();
            if (await DenyUnlessGrantedAsync(conn, UploadPage) is { } deny) return deny;
            const string where = @"
FROM dbo.tblSalarySlipData d
WHERE d.SlipMonth = @month
  AND (@search IS NULL OR d.Ecode LIKE '%' + @search + '%' OR d.EmployeeName LIKE '%' + @search + '%'
       OR d.LocationName LIKE '%' + @search + '%' OR d.Department LIKE '%' + @search + '%'
       OR d.Designation LIKE '%' + @search + '%')";

            void Params(SqlCommand c)
            {
                c.Parameters.Add(new SqlParameter("@month", SqlDbType.VarChar, 10) { Value = monthKey });
                c.Parameters.Add(new SqlParameter("@search", SqlDbType.NVarChar, 200) { Value = (object?)search ?? DBNull.Value });
            }

            // totals for the filtered set (whole month when no search)
            object totals;
            int total;
            await using (var cmd = new SqlCommand($@"
SELECT  Employees      = COUNT(*),
        Gross          = SUM(ISNULL(d.GrossEarningsAmount, 0)),
        Deductions     = SUM(ISNULL(d.GrossDeduction, 0)),
        GrossPay       = SUM(ISNULL(d.GrossNetPay, 0)),
        Reimbursements = SUM(ISNULL(d.Fuel_and_Maintenance,0) + ISNULL(d.Books_and_Periodicals,0) + ISNULL(d.Professional_Attire,0)
                             + ISNULL(d.Driver_Wages,0) + ISNULL(d.Mobile_Bill,0) + ISNULL(d.Meal_Voucher,0)),
        NetPay         = SUM(ISNULL(d.FinalGrossEarnings_Netpay, 0)),
        EmployeePF     = SUM(ISNULL(d.EPF, 0)),
        EmployerPF     = SUM(ISNULL(d.EC_PF, 0)),
        ESIC           = SUM(ISNULL(d.ESIC, 0)),
        Locations      = COUNT(DISTINCT d.LocationName),
        LastUploadOn   = MAX(d.UploadedOn)
{where};", conn))
            {
                Params(cmd);
                await using var r = await cmd.ExecuteReaderAsync();
                await r.ReadAsync();
                total = r.GetInt32(0);
                decimal Dz(int i) => r.IsDBNull(i) ? 0m : r.GetDecimal(i);
                totals = new
                {
                    employees = total,
                    gross = Dz(1),
                    deductions = Dz(2),
                    grossPay = Dz(3),
                    reimbursements = Dz(4),
                    netPay = Dz(5),
                    employeePF = Dz(6),
                    employerPF = Dz(7),
                    esic = Dz(8),
                    locations = r.GetInt32(9),
                    lastUploadOn = r.IsDBNull(10) ? (DateTime?)null : r.GetDateTime(10),
                };
            }

            var rows = new List<Dictionary<string, object?>>();
            var cols = string.Join(", ", Cols.Select(c => $"d.[{c.Db}]"));
            await using (var cmd = new SqlCommand($@"
SELECT {cols}, d.UploadedBy, d.UploadedOn
{where}
ORDER BY d.LocationName, d.Ecode
OFFSET @skip ROWS FETCH NEXT @take ROWS ONLY;", conn))
            {
                Params(cmd);
                cmd.Parameters.Add(new SqlParameter("@skip", SqlDbType.Int) { Value = (page - 1) * pageSize });
                cmd.Parameters.Add(new SqlParameter("@take", SqlDbType.Int) { Value = pageSize });
                await using var r = await cmd.ExecuteReaderAsync();
                while (await r.ReadAsync())
                {
                    var row = new Dictionary<string, object?>();
                    for (int i = 0; i < r.FieldCount; i++)
                        row[r.GetName(i)] = r.IsDBNull(i) ? null : r.GetValue(i);
                    rows.Add(row);
                }
            }

            return Ok(new { status = true, month = monthKey, total, page, pageSize, totals, rows });
        }

        // ==================================================================
        // GET api/SalarySlipV2/month-export?month=Sep-26
        // The whole month as .xlsx, in the upload template's column layout --
        // so it can be corrected and uploaded again as-is.
        // ==================================================================
        [HttpGet("month-export")]
        [RequirePageAccess(UploadPage)]
        public async Task<IActionResult> MonthExport([FromQuery] string month)
        {
            if (!TryParseMonth(month, out var monthKey, out _))
                return BadRequest(new { status = false, message = "Month must look like 'Sep-26'." });

            using var wb = new XLWorkbook();
            var ws = wb.Worksheets.Add("Salary Slip Data");
            for (int i = 0; i < Cols.Length; i++)
            {
                var cell = ws.Cell(1, i + 1);
                cell.Value = Cols[i].Header;
                cell.Style.Font.Bold = true;
                cell.Style.Font.FontColor = XLColor.White;
                cell.Style.Fill.BackgroundColor = XLColor.FromHtml(i == 0 ? "#B91C1C" : "#1D4ED8");
            }

            await using var conn = await OpenAsync();
            if (await DenyUnlessGrantedAsync(conn, UploadPage) is { } deny) return deny;
            await using var cmd = new SqlCommand(
                $"SELECT {string.Join(", ", Cols.Select(c => $"[{c.Db}]"))} FROM dbo.tblSalarySlipData WHERE SlipMonth = @month ORDER BY LocationName, Ecode;", conn);
            cmd.Parameters.Add(new SqlParameter("@month", SqlDbType.VarChar, 10) { Value = monthKey });
            cmd.CommandTimeout = 300;

            int row = 2;
            await using (var r = await cmd.ExecuteReaderAsync())
            {
                while (await r.ReadAsync())
                {
                    for (int i = 0; i < Cols.Length; i++)
                    {
                        if (r.IsDBNull(i)) continue;
                        var cell = ws.Cell(row, i + 1);
                        switch (Cols[i].Kind)
                        {
                            case Kind.Money: cell.Value = r.GetDecimal(i); break;
                            case Kind.Date: cell.Value = r.GetDateTime(i); cell.Style.DateFormat.Format = "dd-MMM-yyyy"; break;
                            default: cell.Value = r.GetValue(i).ToString(); break;
                        }
                    }
                    row++;
                }
            }

            ws.SheetView.FreezeRows(1);
            ws.Columns(1, Cols.Length).Width = 14;
            ws.Column(2).Width = 28;

            using var ms = new MemoryStream();
            wb.SaveAs(ms);
            return File(ms.ToArray(), "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                        $"SalarySlipV2_{monthKey}.xlsx");
        }

        // ==================================================================
        // POST api/SalarySlipV2/delete
        //   { month: 'Sep-26', ecodes: ['V1','V2'] }           -> those employees
        //   { month: 'Sep-26', allMonth: true, confirm: 'Sep-26' } -> whole month
        //
        // Only ever reached from the explicit delete buttons (uploads never
        // delete). Nothing is really lost: tblSalarySlipData is SYSTEM_VERSIONED,
        // so deleted rows stay in tblSalarySlipData_History, and every delete is
        // written to tblSalarySlipDeleteLog (who, when, IP, ecodes, count).
        // ==================================================================
        public class DeleteRequest
        {
            public string? Month { get; set; }
            public List<string>? Ecodes { get; set; }
            public bool AllMonth { get; set; }
            public string? Confirm { get; set; }
        }

        [HttpPost("delete")]
        [RequirePageAccess(UploadPage)]
        public async Task<IActionResult> Delete([FromBody] DeleteRequest req)
        {
            if (!TryParseMonth(req?.Month, out var monthKey, out _))
                return BadRequest(new { status = false, message = "Month must look like 'Sep-26'." });

            var ecodes = (req!.Ecodes ?? new List<string>())
                .Select(e => (e ?? "").Trim().ToUpperInvariant())
                .Where(e => e.Length > 0 && e.Length <= 20)
                .Distinct()
                .ToList();

            if (req.AllMonth)
            {
                // the whole month needs the month typed back as confirmation
                if (!string.Equals((req.Confirm ?? "").Trim(), monthKey, StringComparison.OrdinalIgnoreCase))
                    return BadRequest(new { status = false, message = $"Type {monthKey} to confirm deleting the whole month." });
                ecodes.Clear();
            }
            else if (ecodes.Count == 0)
                return BadRequest(new { status = false, message = "Select at least one employee to delete." });

            await using var conn = await OpenAsync();
            if (await DenyUnlessGrantedAsync(conn, UploadPage) is { } deny) return deny;
            var (empId, myEcode, _) = await CallerAsync(conn);
            var ip = HttpContext.Connection.RemoteIpAddress?.ToString();

            await using var tx = (SqlTransaction)await conn.BeginTransactionAsync();
            try
            {
                int deleted;
                if (req.AllMonth)
                {
                    await using var cmd = new SqlCommand(
                        "DELETE FROM dbo.tblSalarySlipData WHERE SlipMonth = @month;", conn, tx) { CommandTimeout = 300 };
                    cmd.Parameters.Add(new SqlParameter("@month", SqlDbType.VarChar, 10) { Value = monthKey });
                    deleted = await cmd.ExecuteNonQueryAsync();
                }
                else
                {
                    // ecodes as a table-free IN list via STRING_SPLIT on one parameter
                    await using var cmd = new SqlCommand(@"
DELETE d FROM dbo.tblSalarySlipData d
WHERE d.SlipMonth = @month
  AND d.Ecode IN (SELECT LTRIM(RTRIM(value)) FROM STRING_SPLIT(@ecodes, ','));", conn, tx) { CommandTimeout = 300 };
                    cmd.Parameters.Add(new SqlParameter("@month", SqlDbType.VarChar, 10) { Value = monthKey });
                    cmd.Parameters.Add(new SqlParameter("@ecodes", SqlDbType.NVarChar, -1) { Value = string.Join(",", ecodes) });
                    deleted = await cmd.ExecuteNonQueryAsync();
                }

                await using (var log = new SqlCommand(@"
INSERT INTO dbo.tblSalarySlipDeleteLog (SlipMonth, Scope, Ecodes, RowsDeleted, DeletedByEmpId, DeletedBy, IpAddress)
VALUES (@month, @scope, @ecodes, @rows, @empId, @by, @ip);", conn, tx))
                {
                    log.Parameters.Add(new SqlParameter("@month", SqlDbType.VarChar, 10) { Value = monthKey });
                    log.Parameters.Add(new SqlParameter("@scope", SqlDbType.VarChar, 10) { Value = req.AllMonth ? "MONTH" : "ROWS" });
                    log.Parameters.Add(new SqlParameter("@ecodes", SqlDbType.NVarChar, -1) { Value = req.AllMonth ? DBNull.Value : string.Join(",", ecodes) });
                    log.Parameters.Add(new SqlParameter("@rows", SqlDbType.Int) { Value = deleted });
                    log.Parameters.Add(new SqlParameter("@empId", SqlDbType.BigInt) { Value = (object?)empId ?? DBNull.Value });
                    log.Parameters.Add(new SqlParameter("@by", SqlDbType.VarChar, 100) { Value = (object?)myEcode ?? DBNull.Value });
                    log.Parameters.Add(new SqlParameter("@ip", SqlDbType.VarChar, 64) { Value = (object?)ip ?? DBNull.Value });
                    await log.ExecuteNonQueryAsync();
                }

                await tx.CommitAsync();
                return Ok(new
                {
                    status = true,
                    deleted,
                    message = req.AllMonth
                        ? $"{monthKey}: whole month deleted ({deleted} employees). Recoverable from history."
                        : $"{monthKey}: {deleted} employee(s) deleted. Recoverable from history.",
                });
            }
            catch (Exception ex)
            {
                await tx.RollbackAsync();
                return StatusCode(500, new { status = false, message = "Delete failed, nothing was deleted: " + ex.Message });
            }
        }

        // ==================================================================
        // POST api/SalarySlipV2/upload   (multipart: File, Month='Sep-26')
        //
        // All-or-nothing: the whole sheet is validated first; any row error
        // returns the list and writes nothing. Then, in one transaction:
        // bulk copy to a temp table -> fill blanks from Employee Master ->
        // calculate blank totals -> UPDATE existing (month, ecode) rows that
        // actually changed -> INSERT new ones -> log. Never deletes.
        // ==================================================================
        [HttpPost("upload")]
        [RequirePageAccess(UploadPage)]
        [RequestSizeLimit(30_000_000)]
        public async Task<IActionResult> Upload([FromForm] IFormFile? File, [FromForm] string? Month)
        {
            if (File == null || File.Length == 0)
                return BadRequest(new { status = false, message = "Choose an .xlsx file." });
            if (!File.FileName.EndsWith(".xlsx", StringComparison.OrdinalIgnoreCase))
                return BadRequest(new { status = false, message = "Only .xlsx files are supported." });
            if (!TryParseMonth(Month, out var monthKey, out var monthStart))
                return BadRequest(new { status = false, message = "Pick the salary month (e.g. Sep-26)." });

            await using var conn = await OpenAsync();
            if (await DenyUnlessGrantedAsync(conn, UploadPage) is { } deny) return deny;
            var (empId, myEcode, _) = await CallerAsync(conn);

            // ---------- 1. parse + validate ----------
            var table = new DataTable();
            foreach (var c in Cols)
                table.Columns.Add(c.Db, c.Kind switch { Kind.Money => typeof(decimal), Kind.Date => typeof(DateTime), _ => typeof(string) });
            table.Columns.Add("SheetRow", typeof(int));

            var errors = new List<object>();
            var unknownHeaders = new List<string>();
            var seen = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

            try
            {
                using var stream = File.OpenReadStream();
                using var wb = new XLWorkbook(stream);
                var ws = wb.Worksheet(1);

                var headerRow = ws.FirstRowUsed();
                if (headerRow == null)
                    return BadRequest(new { status = false, message = "The sheet is empty." });

                var map = new Dictionary<int, Col>();
                var seenAt = new Dictionary<Col, (int ColNo, string Header)>();
                var duplicates = new List<string>();
                foreach (var cell in headerRow.CellsUsed())
                {
                    var h = cell.GetString().Trim();
                    if (h.Length == 0) continue;
                    if (HeaderLookup.TryGetValue(Norm(h), out var col))
                    {
                        // Two sheet columns meaning the same field (e.g. 'MOBILE BILL' and
                        // 'Mobile Bill' -- headers are matched ignoring case). Taking either one
                        // silently is how a whole column of real values got ignored on
                        // 09-Oct-2026, so refuse the file and name both columns instead.
                        if (seenAt.TryGetValue(col, out var first))
                            duplicates.Add($"'{first.Header}' (column {first.ColNo}) and '{h}' (column {cell.Address.ColumnNumber}) are both read as '{col.Header}'");
                        else
                        {
                            seenAt[col] = (cell.Address.ColumnNumber, h);
                            map[cell.Address.ColumnNumber] = col;
                        }
                    }
                    else
                        unknownHeaders.Add(h);
                }
                if (duplicates.Count > 0)
                    return BadRequest(new
                    {
                        status = false,
                        message = "Rename the duplicate column(s) and upload again - nothing was saved. " + string.Join("; ", duplicates)
                                  + ". For the earnings head use 'Mobile Bill (Earning)'; 'Mobile Bill' is the reimbursement.",
                        unknownHeaders,
                    });
                if (!map.ContainsValue(Cols[0]))
                    return BadRequest(new { status = false, message = "The sheet has no 'Ecode' column. Use the template." });

                foreach (var row in ws.RowsUsed().Where(r => r.RowNumber() > headerRow.RowNumber()))
                {
                    var n = row.RowNumber();
                    var dr = table.NewRow();
                    dr["SheetRow"] = n;
                    var rowOk = true;

                    foreach (var (colNo, col) in map)
                    {
                        var cell = row.Cell(colNo);
                        if (cell.IsEmpty()) continue;
                        try
                        {
                            switch (col.Kind)
                            {
                                case Kind.Money:
                                    var dec = ReadMoney(cell);
                                    if (dec.HasValue) dr[col.Db] = dec.Value;
                                    break;
                                case Kind.Date:
                                    var dt = ReadDate(cell);
                                    if (dt.HasValue) dr[col.Db] = dt.Value;
                                    break;
                                default:
                                    var s = ReadText(cell);
                                    if (s.Length > col.MaxLen)
                                        throw new FormatException($"longer than {col.MaxLen} characters");
                                    if (s.Length > 0) dr[col.Db] = s;
                                    break;
                            }
                        }
                        catch (Exception ex)
                        {
                            rowOk = false;
                            errors.Add(new { row = n, column = col.Header, value = cell.GetFormattedString(), message = ex.Message });
                        }
                    }

                    var ec = dr["Ecode"] as string;
                    if (string.IsNullOrWhiteSpace(ec))
                    {
                        // a row with values but no ecode is an error; a fully blank row is ignored
                        if (Cols.Skip(1).Any(c => dr[c.Db] != DBNull.Value))
                            errors.Add(new { row = n, column = "Ecode", value = "", message = "Ecode is blank" });
                        continue;
                    }
                    ec = ec.Trim().ToUpperInvariant();
                    dr["Ecode"] = ec;

                    if (seen.TryGetValue(ec, out var firstRow))
                    {
                        errors.Add(new { row = n, column = "Ecode", value = ec, message = $"duplicate - also on row {firstRow}" });
                        continue;
                    }
                    seen[ec] = n;
                    if (rowOk) table.Rows.Add(dr);
                }
            }
            catch (Exception ex)
            {
                return BadRequest(new { status = false, message = "Could not read the Excel file: " + ex.Message });
            }

            if (seen.Count == 0 && errors.Count == 0)
                return BadRequest(new { status = false, message = "No employee rows found under the header." });

            // ---------- 2. unknown ecodes ----------
            if (table.Rows.Count > 0)
            {
                var known = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                await using (var cmd = new SqlCommand("SELECT Ecode FROM dbo.tblEmployee WHERE Ecode IS NOT NULL;", conn))
                await using (var r = await cmd.ExecuteReaderAsync())
                    while (await r.ReadAsync()) known.Add(r.GetString(0).Trim());

                foreach (DataRow dr in table.Rows)
                    if (!known.Contains((string)dr["Ecode"]))
                        errors.Add(new { row = (int)dr["SheetRow"], column = "Ecode", value = dr["Ecode"], message = "not found in Employee Master" });
            }

            if (errors.Count > 0)
                return BadRequest(new
                {
                    status = false,
                    message = $"{errors.Count} problem(s) found - nothing was saved. Fix these rows and upload again.",
                    errors = errors.Take(500),
                    unknownHeaders,
                });

            // ---------- 3. write ----------
            var batchId = Guid.NewGuid();
            var ip = HttpContext.Connection.RemoteIpAddress?.ToString();
            var uploader = myEcode ?? empId?.ToString();
            int inserted, updated, unchanged;

            await using var tx = (SqlTransaction)await conn.BeginTransactionAsync();
            try
            {
                var colDefs = string.Join(",\n", Cols.Select(c => $"[{c.Db}] " + c.Kind switch
                {
                    Kind.Money => "decimal(18,2) NULL",
                    Kind.Date => "date NULL",
                    _ => $"nvarchar({c.MaxLen}) NULL",
                }));
                await using (var cmd = new SqlCommand($"CREATE TABLE #stage ({colDefs}, SheetRow int NULL);", conn, tx))
                    await cmd.ExecuteNonQueryAsync();

                using (var bulk = new SqlBulkCopy(conn, SqlBulkCopyOptions.Default, tx) { DestinationTableName = "#stage", BulkCopyTimeout = 300 })
                {
                    foreach (DataColumn dc in table.Columns) bulk.ColumnMappings.Add(dc.ColumnName, dc.ColumnName);
                    await bulk.WriteToServerAsync(table);
                }

                var setList = string.Join(",\n       ", Cols.Skip(1).Select(c => $"t.[{c.Db}] = s.[{c.Db}]"));
                // NULL-safe "anything different?" across every column
                var diffList = string.Join("\n    OR ", Cols.Skip(1).Select(c =>
                    $"(t.[{c.Db}] <> s.[{c.Db}] OR (t.[{c.Db}] IS NULL AND s.[{c.Db}] IS NOT NULL) OR (t.[{c.Db}] IS NOT NULL AND s.[{c.Db}] IS NULL))"));
                var insCols = string.Join(", ", Cols.Select(c => $"[{c.Db}]"));

                var sql = $@"
-- employee details left blank in the sheet: take them from Employee Master
UPDATE s SET
    EmployeeName           = COALESCE(s.EmployeeName, e.[FULL NAME]),
    DateofJoining          = COALESCE(s.DateofJoining, e.DOJ),
    BankName               = COALESCE(s.BankName, e.[BANK NAME]),
    BankAccountNo          = COALESCE(s.BankAccountNo, e.[A/C NO]),
    IfscCode               = COALESCE(s.IfscCode, e.[BANK IFSC CODE]),
    PAN_NO                 = COALESCE(s.PAN_NO, e.[PAN NO]),
    UniversalAccountNumber = COALESCE(s.UniversalAccountNumber, e.[UAN NO]),
    EsicNo                 = COALESCE(s.EsicNo, e.ESICNO),
    Designation            = COALESCE(s.Designation, dg.DesignationName),
    Department             = COALESCE(s.Department, dp.DepartmentName),
    LocationName           = COALESCE(s.LocationName, lm.LocationName)
FROM #stage s
JOIN dbo.tblEmployee e          ON e.Ecode = s.Ecode
LEFT JOIN dbo.tblDesignation dg ON dg.DesignationId = e.DesignationId
LEFT JOIN dbo.tblDepartment  dp ON dp.DepartmentId  = e.DepartmentId
LEFT JOIN dbo.LocationMaster lm ON lm.LocationId    = e.LocationId;

-- totals left blank in the sheet: calculate them
UPDATE #stage SET
    GrossEarningsCTCRef = COALESCE(GrossEarningsCTCRef,
        ISNULL(BasicSalaryBud,0) + ISNULL(CCABud,0) + ISNULL(DABud,0) + ISNULL(HRABud,0) + ISNULL(SpecialAllowanceBud,0)),
    GrossEarningsAmount = COALESCE(GrossEarningsAmount,
        ISNULL(BasicSalary,0) + ISNULL(CCA,0) + ISNULL(DA,0) + ISNULL(HRA,0) + ISNULL(SpecialAllowance,0)
        + ISNULL(Incentive,0) + ISNULL(ExtraAllowance,0)
        + ISNULL(Arrear,0) + ISNULL(Overtime,0) + ISNULL(FoodingAllowance,0) + ISNULL(MobileBillAllowance,0)),
    GrossDeduction = COALESCE(GrossDeduction,
        ISNULL(EPF,0) + ISNULL(ESIC,0) + ISNULL(TDS,0) + ISNULL(PTax,0) + ISNULL(Loan,0) + ISNULL(CashShort,0)
        + ISNULL(DieselDeduction,0) + ISNULL(Penality,0) + ISNULL(Lwf,0));

-- Gross Pay: same rule as sp_GetEmployeeSalarySlipDetailsnew (Net Pay - reimbursements)
-- when Net Pay is given; otherwise earnings - deductions.
UPDATE #stage SET
    GrossNetPay = COALESCE(GrossNetPay,
        CASE WHEN FinalGrossEarnings_Netpay IS NOT NULL
             THEN FinalGrossEarnings_Netpay - (ISNULL(Fuel_and_Maintenance,0) + ISNULL(Books_and_Periodicals,0)
                  + ISNULL(Professional_Attire,0) + ISNULL(Driver_Wages,0) + ISNULL(Mobile_Bill,0) + ISNULL(Meal_Voucher,0))
             ELSE GrossEarningsAmount - GrossDeduction END);

UPDATE #stage SET
    FinalGrossEarnings_Netpay = COALESCE(FinalGrossEarnings_Netpay,
        GrossNetPay + ISNULL(Fuel_and_Maintenance,0) + ISNULL(Books_and_Periodicals,0) + ISNULL(Professional_Attire,0)
        + ISNULL(Driver_Wages,0) + ISNULL(Mobile_Bill,0) + ISNULL(Meal_Voucher,0));

DECLARE @upd int, @same int, @ins int;

-- existing rows for this month that actually changed
UPDATE t SET
       {setList},
       t.UploadBatchId = @batch, t.UploadedBy = @by, t.UploadedOn = GETDATE()
FROM dbo.tblSalarySlipData t
JOIN #stage s ON s.Ecode = t.Ecode
WHERE t.SlipMonth = @month
  AND ({diffList});
SET @upd = @@ROWCOUNT;

SELECT @same = COUNT(*) FROM #stage s
WHERE EXISTS (SELECT 1 FROM dbo.tblSalarySlipData t WHERE t.SlipMonth = @month AND t.Ecode = s.Ecode);
SET @same = @same - @upd;

INSERT INTO dbo.tblSalarySlipData (SlipMonth, MonthStart, {insCols}, UploadBatchId, UploadedBy, UploadedOn)
SELECT @month, @monthStart, {string.Join(", ", Cols.Select(c => $"s.[{c.Db}]"))}, @batch, @by, GETDATE()
FROM #stage s
WHERE NOT EXISTS (SELECT 1 FROM dbo.tblSalarySlipData t WHERE t.SlipMonth = @month AND t.Ecode = s.Ecode);
SET @ins = @@ROWCOUNT;

INSERT INTO dbo.tblSalarySlipUploadLog
    (UploadBatchId, SlipMonth, FileName, RowsInFile, Inserted, Updated, Unchanged, UploadedByEmpId, UploadedBy, IpAddress)
VALUES (@batch, @month, @file, @rows, @ins, @upd, @same, @empId, @by, @ip);

DROP TABLE #stage;

SELECT @ins, @upd, @same;";

                await using (var cmd = new SqlCommand(sql, conn, tx) { CommandTimeout = 300 })
                {
                    cmd.Parameters.Add(new SqlParameter("@month", SqlDbType.VarChar, 10) { Value = monthKey });
                    cmd.Parameters.Add(new SqlParameter("@monthStart", SqlDbType.Date) { Value = monthStart });
                    cmd.Parameters.Add(new SqlParameter("@batch", SqlDbType.UniqueIdentifier) { Value = batchId });
                    cmd.Parameters.Add(new SqlParameter("@by", SqlDbType.VarChar, 100) { Value = (object?)uploader ?? DBNull.Value });
                    cmd.Parameters.Add(new SqlParameter("@empId", SqlDbType.BigInt) { Value = (object?)empId ?? DBNull.Value });
                    cmd.Parameters.Add(new SqlParameter("@ip", SqlDbType.VarChar, 64) { Value = (object?)ip ?? DBNull.Value });
                    cmd.Parameters.Add(new SqlParameter("@file", SqlDbType.NVarChar, 260) { Value = Path.GetFileName(File.FileName) });
                    cmd.Parameters.Add(new SqlParameter("@rows", SqlDbType.Int) { Value = table.Rows.Count });

                    await using var r = await cmd.ExecuteReaderAsync();
                    await r.ReadAsync();
                    inserted = r.GetInt32(0); updated = r.GetInt32(1); unchanged = r.GetInt32(2);
                }

                await tx.CommitAsync();
            }
            catch (Exception ex)
            {
                await tx.RollbackAsync();
                return StatusCode(500, new { status = false, message = "Upload failed, nothing was saved: " + ex.Message });
            }

            return Ok(new
            {
                status = true,
                message = $"{monthKey}: {inserted} new, {updated} updated, {unchanged} unchanged.",
                month = monthKey,
                inserted,
                updated,
                unchanged,
                unknownHeaders,
            });
        }

        // ---------- cell readers ----------
        private static decimal? ReadMoney(IXLCell cell)
        {
            if (cell.DataType == XLDataType.Number) return Math.Round((decimal)cell.GetDouble(), 2);
            var s = cell.GetString().Trim().Replace(",", "").Replace("₹", "");
            if (s.Length == 0 || s == "-") return null;
            if (decimal.TryParse(s, NumberStyles.Number, CultureInfo.InvariantCulture, out var d)) return Math.Round(d, 2);
            throw new FormatException("not a number");
        }

        private static readonly string[] DateFormats =
            { "dd-MMM-yyyy", "dd-MMM-yy", "d-MMM-yyyy", "d-MMM-yy", "dd-MM-yyyy", "dd/MM/yyyy", "d/M/yyyy", "yyyy-MM-dd", "dd.MM.yyyy" };

        private static DateTime? ReadDate(IXLCell cell)
        {
            if (cell.DataType == XLDataType.DateTime) return cell.GetDateTime().Date;
            if (cell.DataType == XLDataType.Number) return DateTime.FromOADate(cell.GetDouble()).Date;
            var s = cell.GetString().Trim();
            if (s.Length == 0) return null;
            if (DateTime.TryParseExact(s, DateFormats, CultureInfo.InvariantCulture, DateTimeStyles.None, out var d)) return d.Date;
            throw new FormatException("not a date (use dd-MMM-yyyy)");
        }

        // Numbers typed into text columns (account no, UAN) must not come back as 1.23E+11.
        private static string ReadText(IXLCell cell) =>
            cell.DataType == XLDataType.Number
                ? cell.GetDouble().ToString("0.##########", CultureInfo.InvariantCulture)
                : cell.GetString().Trim();
    }
}
