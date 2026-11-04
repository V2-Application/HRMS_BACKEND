using HRMSAPI.DTO;
using HRMSAPI.Interfaces;
using Microsoft.Data.SqlClient;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;
using System.Data;

namespace HRMSAPI.Implementation
{
    /// <summary>
    /// Read-only, store-wise attendance feed for the store team's own application.
    ///
    /// Source is dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test — the
    /// MATERIALISED attendance table the attendance screen itself reads. Nothing here
    /// computes attendance; a row only changes when the merge job rewrites it
    /// (usp_MergeMonthlyPunchesRange_Optimized), so this feed shows exactly what the
    /// HRMS screens show, no more and no less.
    ///
    /// Written as parameterised raw SQL rather than EF: the filters are all optional
    /// multi-value lists, and the table is ~27M rows, so the shape of the WHERE clause
    /// matters more than composability. Every caller value is bound as a parameter —
    /// no user text is ever concatenated into the statement.
    /// </summary>
    public class StoreAttendanceService : IStoreAttendanceService
    {
        private readonly IConfiguration _configuration;
        private readonly ILogger<StoreAttendanceService> _logger;

        // Guardrails. The table holds ~68,000 rows PER DAY across 810 stores, so an
        // unbounded page or date range is an easy way to flatten the server.
        private const int MaxPageSize = 5000;
        private const int DefaultPageSize = 500;
        private const int MaxRangeDays = 366;

        // ECodes per working-days query. SQL Server caps a statement at 2,100 parameters and a
        // full page can hold MaxPageSize distinct employees, so the IN list is sent in chunks.
        private const int ECodeChunkSize = 1000;

        public StoreAttendanceService(IConfiguration configuration, ILogger<StoreAttendanceService> logger)
        {
            _configuration = configuration;
            _logger = logger;
        }

        public async Task<(StoreAttendancePagedDto? Result, string? Error)> GetStoreAttendanceAsync(
            StoreAttendanceRequestDto request, CancellationToken cancellationToken = default)
        {
            if (request == null)
                return (null, "Request body is required.");

            // ---- mandatory: STCodes, Month, Year --------------------------------
            var stCodes = request.STCodes?
                .Where(v => !string.IsNullOrWhiteSpace(v))
                .Select(v => v.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();

            if (stCodes == null || stCodes.Count == 0)
                return (null, "STCodes is required — supply at least one store code.");
            if (!request.Month.HasValue)
                return (null, "Month is required (1-12).");
            if (!request.Year.HasValue)
                return (null, "Year is required (four-digit).");
            if (request.Month.Value < 1 || request.Month.Value > 12)
                return (null, "Month must be between 1 and 12.");
            if (request.Year.Value < 2000 || request.Year.Value > 2999)
                return (null, "Year must be a four-digit year.");

            // The month is always the window.
            var fromDate = new DateTime(request.Year.Value, request.Month.Value, 1);
            var toDate = fromDate.AddMonths(1).AddDays(-1);

            // Optional specific days, which must sit inside that month. Rejecting an
            // out-of-month date is deliberate: silently dropping it would return an
            // empty result the caller could not explain.
            var dates = request.Dates?.Select(d => d.Date).Distinct().OrderBy(d => d).ToList();
            if (dates != null && dates.Count > 0)
            {
                var stray = dates.FirstOrDefault(d => d < fromDate || d > toDate);
                if (stray != default)
                    return (null, $"Date {stray:yyyy-MM-dd} is outside {request.Year:0000}-{request.Month:00}. Every date must fall within the selected month.");
            }

            var pageNumber = request.PageNumber < 1 ? 1 : request.PageNumber;
            var pageSize = request.PageSize <= 0 ? DefaultPageSize
                         : request.PageSize > MaxPageSize ? MaxPageSize
                         : request.PageSize;

            var where = new List<string> { "p.AttendanceDate BETWEEN @FromDate AND @ToDate" };
            var parameters = new List<SqlParameter>
            {
                new SqlParameter("@FromDate", SqlDbType.Date) { Value = fromDate },
                new SqlParameter("@ToDate",   SqlDbType.Date) { Value = toDate }
            };

            // Each list becomes an IN (...) of individually bound parameters.
            AddStringList(where, parameters, stCodes,              "p.STCode",          "st");
            AddStringList(where, parameters, request.ECodes,       "p.ECode",           "ec");
            AddStringList(where, parameters, request.Departments,  "p.DepartmentName",  "dept");
            AddStringList(where, parameters, request.Designations, "p.DesignationName", "desg");
            AddStringList(where, parameters, request.Statuses,     "p.Status",          "stat");
            AddStringList(where, parameters, request.ShiftNames,   "p.ShiftName",       "shift");

            AddIntList(where, parameters, request.ZoneIds,    "l.ZoneId",    "zone");
            AddIntList(where, parameters, request.RegionIds,  "l.RegionId",  "region");
            AddIntList(where, parameters, request.ClusterIds, "l.ClusterId", "cluster");
            AddIntList(where, parameters, request.StateIds,   "l.StateId",   "state");

            // Specific days, narrowing inside the month window already applied above.
            if (dates != null && dates.Count > 0)
            {
                var names = new List<string>(dates.Count);
                for (var i = 0; i < dates.Count; i++)
                {
                    var name = $"@dt{i}";
                    names.Add(name);
                    parameters.Add(new SqlParameter(name, SqlDbType.Date) { Value = dates[i] });
                }
                where.Add($"p.AttendanceDate IN ({string.Join(", ", names)})");
            }

            if (request.IsOnLeave.HasValue)
            {
                // IsOnLeave is an int column, not a bit: treat any non-zero as "on leave".
                where.Add(request.IsOnLeave.Value ? "ISNULL(p.IsOnLeave,0) <> 0" : "ISNULL(p.IsOnLeave,0) = 0");
            }
            if (request.IsRegularize.HasValue)
            {
                parameters.Add(new SqlParameter("@IsRegularize", SqlDbType.Bit) { Value = request.IsRegularize.Value });
                where.Add("ISNULL(p.IsRegularize,0) = @IsRegularize");
            }
            if (request.IsHoliday.HasValue)
            {
                where.Add(request.IsHoliday.Value ? "ISNULL(p.IsHoliday,0) <> 0" : "ISNULL(p.IsHoliday,0) = 0");
            }

            var whereSql = string.Join("\n              AND ", where);

            // tblLocation is joined on STCode for the hierarchy columns. LEFT JOIN so a row
            // whose store is missing from the master still comes back rather than vanishing
            // silently — except when the caller filtered on a hierarchy value, which
            // necessarily excludes unmapped stores.
            //
            // The employee join is INNER only when the caller wants active staff, so the
            // default path costs a join but the "include leavers" path stays a plain scan.
            // Plain "=" on ECode: SQL Server ignores TRAILING spaces in varchar comparison,
            // and the attendance table pads some codes, so LTRIM/RTRIM would only cost the
            // index seek without changing which rows match (verified: identical row counts).
            var employeeJoin = request.ActiveEmployeesOnly
                ? @"
        INNER JOIN dbo.tblEmployee AS e WITH (NOLOCK)
               ON e.Ecode COLLATE DATABASE_DEFAULT = p.ECode COLLATE DATABASE_DEFAULT
              AND e.IsActive = 1
              AND ISNULL(e.IsDeleted, 0) = 0"
                : string.Empty;

            var fromSql = $@"
        FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test AS p WITH (NOLOCK){employeeJoin}
        LEFT JOIN dbo.tblLocation AS l WITH (NOLOCK)
               ON l.STCode COLLATE DATABASE_DEFAULT = p.STCode COLLATE DATABASE_DEFAULT";

            var connectionString = _configuration.GetConnectionString("DefaultConnection");
            var result = new StoreAttendancePagedDto
            {
                FromDate = fromDate,
                ToDate = toDate,
                PageNumber = pageNumber,
                PageSize = pageSize
            };

            await using var connection = new SqlConnection(connectionString);
            await connection.OpenAsync(cancellationToken);

            if (request.IncludeTotal)
            {
                var countSql = $"SELECT COUNT_BIG(*) {fromSql}\n        WHERE {whereSql};";
                await using var countCmd = new SqlCommand(countSql, connection) { CommandTimeout = 600 };
                foreach (var p in parameters) countCmd.Parameters.Add(Clone(p));

                var scalar = await countCmd.ExecuteScalarAsync(cancellationToken);
                var total = scalar == null || scalar == DBNull.Value ? 0L : Convert.ToInt64(scalar);
                result.TotalRows = total;
                result.TotalPages = (int)Math.Ceiling(total / (double)pageSize);
            }

            // Deterministic ordering is required for OFFSET/FETCH to page correctly.
            // EmployeeId is the tiebreaker so rows never repeat or go missing between pages.
            var pageSql = $@"
        SELECT
              p.EmpAttendanceId, p.EmployeeId, p.EmployeeName, p.ECode, p.AttendanceDate,
              p.Machine_Type AS MachineType, p.DesignationName, p.LocationName, p.STCode, p.DepartmentName,
              p.ShiftName, p.ShiftStartTime, p.ShiftEndTime, p.IsHoliday, p.HolidayName,
              p.PunchIn, p.PunchOut,
              p.Punch1, p.Punch2, p.Punch3, p.Punch4, p.Punch5, p.Punch6,
              p.Punch7, p.Punch8, p.Punch9, p.Punch10, p.Punch11, p.Punch12,
              p.ValidPunchCount, p.RegularizePunchIn, p.RegularizePuncOut AS RegularizePunchOut,
              p.IsRegularize, p.IsOnLeave, p.TotalWorkingMinutes, p.LateMinutes, p.EarlyMinutes,
              p.Status, p.TotalWorkingDays, p.TotalMonthlyWorkingHours, p.Location, p.PunchSource,
              l.ZoneId, l.RegionId, l.ClusterId, l.StateId
        {fromSql}
        WHERE {whereSql}
        ORDER BY p.AttendanceDate, p.STCode, p.ECode, p.EmployeeId
        OFFSET @Offset ROWS FETCH NEXT @PageSize ROWS ONLY;";

            await using var cmd = new SqlCommand(pageSql, connection) { CommandTimeout = 600 };
            foreach (var p in parameters) cmd.Parameters.Add(Clone(p));
            cmd.Parameters.Add(new SqlParameter("@Offset", SqlDbType.Int) { Value = (pageNumber - 1) * pageSize });
            cmd.Parameters.Add(new SqlParameter("@PageSize", SqlDbType.Int) { Value = pageSize });

            await using var reader = await cmd.ExecuteReaderAsync(cancellationToken);

            var o = new Ordinals(reader);
            while (await reader.ReadAsync(cancellationToken))
            {
                result.Rows.Add(new StoreAttendanceRowDto
                {
                    EmpAttendanceId = o.Int(reader, o.EmpAttendanceId),
                    EmployeeId = o.Long(reader, o.EmployeeId) ?? 0,
                    EmployeeName = o.Str(reader, o.EmployeeName),
                    ECode = o.Str(reader, o.ECode),
                    AttendanceDate = o.Date(reader, o.AttendanceDate),
                    MachineType = o.Str(reader, o.MachineType),
                    DesignationName = o.Str(reader, o.DesignationName),
                    LocationName = o.Str(reader, o.LocationName),
                    STCode = o.Str(reader, o.STCode),
                    DepartmentName = o.Str(reader, o.DepartmentName),

                    ShiftName = o.Str(reader, o.ShiftName),
                    ShiftStartTime = o.Time(reader, o.ShiftStartTime),
                    ShiftEndTime = o.Time(reader, o.ShiftEndTime),
                    IsHoliday = o.Int(reader, o.IsHoliday),
                    HolidayName = o.Str(reader, o.HolidayName),

                    PunchIn = o.Time(reader, o.PunchIn),
                    PunchOut = o.Time(reader, o.PunchOut),
                    Punch1 = o.Str(reader, o.Punch1),
                    Punch2 = o.Str(reader, o.Punch2),
                    Punch3 = o.Str(reader, o.Punch3),
                    Punch4 = o.Str(reader, o.Punch4),
                    Punch5 = o.Str(reader, o.Punch5),
                    Punch6 = o.Str(reader, o.Punch6),
                    Punch7 = o.Str(reader, o.Punch7),
                    Punch8 = o.Str(reader, o.Punch8),
                    Punch9 = o.Str(reader, o.Punch9),
                    Punch10 = o.Str(reader, o.Punch10),
                    Punch11 = o.Str(reader, o.Punch11),
                    Punch12 = o.Str(reader, o.Punch12),
                    ValidPunchCount = o.Int(reader, o.ValidPunchCount),

                    RegularizePunchIn = o.Time(reader, o.RegularizePunchIn),
                    RegularizePunchOut = o.Time(reader, o.RegularizePunchOut),
                    IsRegularize = o.Bool(reader, o.IsRegularize),
                    IsOnLeave = o.Int(reader, o.IsOnLeave),

                    TotalWorkingMinutes = o.Str(reader, o.TotalWorkingMinutes),
                    LateMinutes = o.Int(reader, o.LateMinutes),
                    EarlyMinutes = o.Int(reader, o.EarlyMinutes),
                    Status = o.Str(reader, o.Status),
                    TotalWorkingDays = o.Dec(reader, o.TotalWorkingDays),
                    TotalMonthlyWorkingHours = o.Str(reader, o.TotalMonthlyWorkingHours),
                    Location = o.Str(reader, o.Location),
                    PunchSource = o.Str(reader, o.PunchSource),

                    ZoneId = o.Int(reader, o.ZoneId),
                    RegionId = o.Int(reader, o.RegionId),
                    ClusterId = o.Int(reader, o.ClusterId),
                    StateId = o.Int(reader, o.StateId)
                });
            }

            // Close before the working-days aggregate below: MARS is off, so the connection
            // carries one reader at a time and the `await using` above would still be holding
            // this one open when that second command runs.
            await reader.CloseAsync();

            result.ReturnedRows = result.Rows.Count;

            await ApplyPunchLocationsAsync(connection, result, fromDate, toDate, cancellationToken);

            await ApplyCalendarMonthWorkingDaysAsync(
                connection, result, fromDate, toDate, cancellationToken);

            return (result, null);
        }

        /// <summary>
        /// Fills the store each punch was actually made at (see PunchLocationLookup). The stored
        /// Location column is the employee's home store, so punches at another store were reported
        /// against the wrong one. Location becomes the punch-in device's store when it is known.
        /// </summary>
        private static async Task ApplyPunchLocationsAsync(
            SqlConnection connection,
            StoreAttendancePagedDto result,
            DateTime fromDate,
            DateTime toDate,
            CancellationToken cancellationToken)
        {
            if (result.Rows.Count == 0) return;

            var map = await PunchLocationLookup.LoadAsync(
                connection, result.Rows.Select(r => r.ECode), fromDate, toDate, cancellationToken);
            if (map.Count == 0) return;

            foreach (var row in result.Rows)
            {
                var punches = new[] { row.Punch1, row.Punch2, row.Punch3, row.Punch4, row.Punch5, row.Punch6,
                                      row.Punch7, row.Punch8, row.Punch9, row.Punch10, row.Punch11, row.Punch12 };
                var locs = new Dictionary<string, string>();
                for (var n = 0; n < punches.Length; n++)
                {
                    var st = PunchLocationLookup.Find(map, row.ECode, row.AttendanceDate, PunchLocationLookup.ParseTime(punches[n]));
                    if (st != null) locs["Punch" + (n + 1)] = st;
                }
                row.PunchLocations = locs.Count > 0 ? locs : null;
                row.PunchInLocation = PunchLocationLookup.Find(map, row.ECode, row.AttendanceDate, row.PunchIn);
                row.PunchOutLocation = PunchLocationLookup.Find(map, row.ECode, row.AttendanceDate, row.PunchOut);
                row.Location = row.PunchInLocation ?? row.PunchOutLocation ?? row.Location;
            }
        }

        /// <summary>
        /// Overwrites TotalWorkingDays with the employee's total for the CALENDAR month
        /// requested — 1st to month end, NOT the 26th-to-25th pay cycle.
        ///
        /// WHY THE STORED COLUMN CANNOT BE USED
        /// dbo.usp_GetMonthlyPunchesRange_Optimized_new_3 computes TotalWorkingDays as
        /// SUM(WorkDayValue) over the @FromDate..@ToDate range it was CALLED with, then stamps
        /// that single total onto every row it returns for the employee. The merge job runs on
        /// whatever range it is given, so the stored value tracks the last merge, not any month.
        /// Measured on prod for V41797 on 2026-09-28: rows dated 01-20 Sep carried 24.0 (the
        /// total for 14-Aug..20-Sep) and rows dated 21-28 Sep carried 6.0 (21-28 Sep) — while
        /// September itself is 18.0. The value even changes mid-month.
        ///
        /// So it is recomputed here from the per-day Status values, which the merge job derives
        /// from the same minute thresholds as WorkDayValue:
        ///     Present / Manual Present / GF  -> 1.0      (minutes >= full day)
        ///     Half Day Absent                -> 0.5
        ///     Quarter Day Absent             -> 0.75
        ///     holiday row                    -> 0.0      (WorkDayValue zeroes holidays outright)
        ///     anything else                  -> 0.0      (Absent, Weekly Off, On Leave, MIS)
        /// Checked against the proc over 01-30 Sep 2026 on 2026-09-28: CT00011 18.00,
        /// CT00026 25.00, CT00028 24.50, V23911 12.00, V57684 0.00, V59438 0.00 — identical,
        /// fractions included. V41780 came out 10.25 here against the proc's 10.50, because the
        /// proc was redeployed on 25-Sep and those stored rows have not been re-merged since.
        /// This feed deliberately reports what the stored table holds, which is what the HRMS
        /// attendance screens also show.
        ///
        /// The window is always the full calendar month, so a caller narrowing to specific Dates
        /// or Statuses still gets the month's total rather than a total of the filtered days.
        /// Aggregated per employee across every store they have rows in, matching what the proc
        /// does for an ECode, so a mid-month transfer keeps one total instead of splitting it.
        /// </summary>
        private static async Task ApplyCalendarMonthWorkingDaysAsync(
            SqlConnection connection,
            StoreAttendancePagedDto result,
            DateTime fromDate,
            DateTime toDate,
            CancellationToken cancellationToken)
        {
            var eCodes = result.Rows
                .Select(r => r.ECode)
                .Where(c => !string.IsNullOrWhiteSpace(c))
                .Select(c => c!.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();

            if (eCodes.Count == 0) return;

            var totals = new Dictionary<string, decimal>(StringComparer.OrdinalIgnoreCase);

            // Chunked because SQL Server allows at most 2,100 parameters per statement and a
            // page may carry up to MaxPageSize (5,000) distinct employees — a single-date
            // request across many stores reaches that easily. One IN list per chunk, plus the
            // two dates, stays well inside the limit.
            for (var offset = 0; offset < eCodes.Count; offset += ECodeChunkSize)
            {
                var chunk = eCodes.GetRange(offset, Math.Min(ECodeChunkSize, eCodes.Count - offset));

                var names = new List<string>(chunk.Count);
                var parameters = new List<SqlParameter>(chunk.Count + 2)
                {
                    new SqlParameter("@FromDate", SqlDbType.Date) { Value = fromDate },
                    new SqlParameter("@ToDate",   SqlDbType.Date) { Value = toDate }
                };
                for (var i = 0; i < chunk.Count; i++)
                {
                    var name = $"@wd{i}";
                    names.Add(name);
                    // VarChar, NOT NVarChar: ECode is varchar(20). An nvarchar parameter wins on
                    // datatype precedence and makes SQL Server convert the COLUMN on every row,
                    // which stops IX_Target_ECode_Date seeking and turns this into a scan of all
                    // ~27.7M rows. Measured on prod for 500 codes: 13,455 ms as nvarchar against
                    // 251 ms as varchar, same results.
                    parameters.Add(new SqlParameter(name, SqlDbType.VarChar, 20) { Value = chunk[i] });
                }

                // No join back to tblEmployee. These ECodes came off rows the page query already
                // returned, so ActiveEmployeesOnly has been applied to them once; re-applying it
                // here only costs a collation-forced scan. It would also be wrong for
                // ActiveEmployeesOnly = false, where the page deliberately includes leavers.
                var sql = $@"
        SELECT p.ECode,
               WorkingDays = SUM(
                   CASE
                       WHEN ISNULL(p.IsHoliday, 0) <> 0          THEN 0.0
                       WHEN p.Status = 'Present'                 THEN 1.0
                       WHEN p.Status = 'Manual Present'          THEN 1.0
                       WHEN p.Status = 'GF'                      THEN 1.0
                       WHEN p.Status = 'Quarter Day Absent'      THEN 0.75
                       WHEN p.Status = 'Half Day Absent'         THEN 0.5
                       ELSE 0.0
                   END)
        FROM dbo.tbl_fn_GetMonthlyPunchesRange_productionnewnick_test AS p WITH (NOLOCK)
        WHERE p.AttendanceDate BETWEEN @FromDate AND @ToDate
          AND p.ECode IN ({string.Join(", ", names)})
        GROUP BY p.ECode;";

                await using var cmd = new SqlCommand(sql, connection) { CommandTimeout = 600 };
                foreach (var p in parameters) cmd.Parameters.Add(p);

                await using var reader = await cmd.ExecuteReaderAsync(cancellationToken);
                while (await reader.ReadAsync(cancellationToken))
                {
                    if (reader.IsDBNull(0)) continue;
                    totals[reader.GetString(0).Trim()] = reader.IsDBNull(1) ? 0m : reader.GetDecimal(1);
                }
                await reader.CloseAsync();
            }

            foreach (var row in result.Rows)
            {
                var code = row.ECode?.Trim();
                row.TotalWorkingDays = code != null && totals.TryGetValue(code, out var days) ? days : 0m;
            }
        }

        // ---- filter builders --------------------------------------------------
        // Values are bound one parameter per item. Blank entries are dropped so a
        // trailing empty string in the caller's array cannot silently exclude everything.

        private static void AddStringList(List<string> where, List<SqlParameter> parameters,
            List<string>? values, string column, string prefix)
        {
            var clean = values?.Where(v => !string.IsNullOrWhiteSpace(v))
                               .Select(v => v.Trim())
                               .Distinct(StringComparer.OrdinalIgnoreCase)
                               .ToList();
            if (clean == null || clean.Count == 0) return;

            var names = new List<string>(clean.Count);
            for (var i = 0; i < clean.Count; i++)
            {
                var name = $"@{prefix}{i}";
                names.Add(name);
                parameters.Add(new SqlParameter(name, SqlDbType.VarChar, 200) { Value = clean[i] });
            }
            where.Add($"{column} IN ({string.Join(", ", names)})");
        }

        private static void AddIntList(List<string> where, List<SqlParameter> parameters,
            List<int>? values, string column, string prefix)
        {
            var clean = values?.Distinct().ToList();
            if (clean == null || clean.Count == 0) return;

            var names = new List<string>(clean.Count);
            for (var i = 0; i < clean.Count; i++)
            {
                var name = $"@{prefix}{i}";
                names.Add(name);
                parameters.Add(new SqlParameter(name, SqlDbType.Int) { Value = clean[i] });
            }
            where.Add($"{column} IN ({string.Join(", ", names)})");
        }

        // A SqlParameter instance cannot be attached to two commands, so the count
        // query and the page query each get their own copy.
        private static SqlParameter Clone(SqlParameter p) =>
            new SqlParameter(p.ParameterName, p.SqlDbType) { Value = p.Value, Size = p.Size };

        /// <summary>
        /// Ordinals resolved once per reader instead of per row — GetOrdinal by name for
        /// 46 columns across thousands of rows is measurable overhead.
        /// </summary>
        private sealed class Ordinals
        {
            public readonly int EmpAttendanceId, EmployeeId, EmployeeName, ECode, AttendanceDate,
                MachineType, DesignationName, LocationName, STCode, DepartmentName,
                ShiftName, ShiftStartTime, ShiftEndTime, IsHoliday, HolidayName,
                PunchIn, PunchOut, Punch1, Punch2, Punch3, Punch4, Punch5, Punch6,
                Punch7, Punch8, Punch9, Punch10, Punch11, Punch12, ValidPunchCount,
                RegularizePunchIn, RegularizePunchOut, IsRegularize, IsOnLeave,
                TotalWorkingMinutes, LateMinutes, EarlyMinutes, Status, TotalWorkingDays,
                TotalMonthlyWorkingHours, Location, PunchSource,
                ZoneId, RegionId, ClusterId, StateId;

            public Ordinals(SqlDataReader r)
            {
                EmpAttendanceId = r.GetOrdinal("EmpAttendanceId");
                EmployeeId = r.GetOrdinal("EmployeeId");
                EmployeeName = r.GetOrdinal("EmployeeName");
                ECode = r.GetOrdinal("ECode");
                AttendanceDate = r.GetOrdinal("AttendanceDate");
                MachineType = r.GetOrdinal("MachineType");
                DesignationName = r.GetOrdinal("DesignationName");
                LocationName = r.GetOrdinal("LocationName");
                STCode = r.GetOrdinal("STCode");
                DepartmentName = r.GetOrdinal("DepartmentName");
                ShiftName = r.GetOrdinal("ShiftName");
                ShiftStartTime = r.GetOrdinal("ShiftStartTime");
                ShiftEndTime = r.GetOrdinal("ShiftEndTime");
                IsHoliday = r.GetOrdinal("IsHoliday");
                HolidayName = r.GetOrdinal("HolidayName");
                PunchIn = r.GetOrdinal("PunchIn");
                PunchOut = r.GetOrdinal("PunchOut");
                Punch1 = r.GetOrdinal("Punch1");
                Punch2 = r.GetOrdinal("Punch2");
                Punch3 = r.GetOrdinal("Punch3");
                Punch4 = r.GetOrdinal("Punch4");
                Punch5 = r.GetOrdinal("Punch5");
                Punch6 = r.GetOrdinal("Punch6");
                Punch7 = r.GetOrdinal("Punch7");
                Punch8 = r.GetOrdinal("Punch8");
                Punch9 = r.GetOrdinal("Punch9");
                Punch10 = r.GetOrdinal("Punch10");
                Punch11 = r.GetOrdinal("Punch11");
                Punch12 = r.GetOrdinal("Punch12");
                ValidPunchCount = r.GetOrdinal("ValidPunchCount");
                RegularizePunchIn = r.GetOrdinal("RegularizePunchIn");
                RegularizePunchOut = r.GetOrdinal("RegularizePunchOut");
                IsRegularize = r.GetOrdinal("IsRegularize");
                IsOnLeave = r.GetOrdinal("IsOnLeave");
                TotalWorkingMinutes = r.GetOrdinal("TotalWorkingMinutes");
                LateMinutes = r.GetOrdinal("LateMinutes");
                EarlyMinutes = r.GetOrdinal("EarlyMinutes");
                Status = r.GetOrdinal("Status");
                TotalWorkingDays = r.GetOrdinal("TotalWorkingDays");
                TotalMonthlyWorkingHours = r.GetOrdinal("TotalMonthlyWorkingHours");
                Location = r.GetOrdinal("Location");
                PunchSource = r.GetOrdinal("PunchSource");
                ZoneId = r.GetOrdinal("ZoneId");
                RegionId = r.GetOrdinal("RegionId");
                ClusterId = r.GetOrdinal("ClusterId");
                StateId = r.GetOrdinal("StateId");
            }

            public string? Str(SqlDataReader r, int i) => r.IsDBNull(i) ? null : r.GetValue(i)?.ToString();
            public int? Int(SqlDataReader r, int i) => r.IsDBNull(i) ? null : Convert.ToInt32(r.GetValue(i));
            public long? Long(SqlDataReader r, int i) => r.IsDBNull(i) ? null : Convert.ToInt64(r.GetValue(i));
            public bool? Bool(SqlDataReader r, int i) => r.IsDBNull(i) ? null : Convert.ToBoolean(r.GetValue(i));
            public decimal? Dec(SqlDataReader r, int i) => r.IsDBNull(i) ? null : Convert.ToDecimal(r.GetValue(i));
            public DateTime? Date(SqlDataReader r, int i) => r.IsDBNull(i) ? null : Convert.ToDateTime(r.GetValue(i));
            public TimeSpan? Time(SqlDataReader r, int i)
            {
                if (r.IsDBNull(i)) return null;
                var v = r.GetValue(i);
                if (v is TimeSpan ts) return ts;
                return TimeSpan.TryParse(v?.ToString(), out var parsed) ? parsed : null;
            }
        }
    }
}
