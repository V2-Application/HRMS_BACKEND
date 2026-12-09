using System.Data;
using Microsoft.Data.SqlClient;

namespace HRMSAPI.Implementation
{
    /// <summary>
    /// Store (ST Code) each biometric punch was actually made at, keyed by ECode + date + punch time.
    ///
    /// The attendance table's Location / STCode columns hold the employee's HOME store, not the
    /// device punched, so an employee of HU98 punching at U105 still showed HU98 (03-Nov-2026).
    /// The real device is in dbo.tblAttendancePunchLocation (Agent job "PUNCH LOCATION", one-day
    /// lag), mapped to an ST Code through dbo.tblBiomaxAttendanceLocationMap — the same source the
    /// attendance Excel export uses. Days the job has not loaded yet are read live from ATTLOG.
    /// Punches matched on time rather than PunchNo, because callers number punches differently.
    /// </summary>
    public static class PunchLocationLookup
    {
        private const int ECodeChunkSize = 1000;

        public static string Key(string ecode, DateTime date, TimeSpan time) =>
            $"{ecode.Trim().ToUpperInvariant()}|{date:yyyy-MM-dd}|{time.Hours:00}:{time.Minutes:00}:{time.Seconds:00}";

        /// <summary>Parses a punch string ("08:31:51", "08:31:51.0000000"); null for blank / 00:00:00.</summary>
        public static TimeSpan? ParseTime(string? s)
        {
            if (string.IsNullOrWhiteSpace(s) || !TimeSpan.TryParse(s, out var t) || t == TimeSpan.Zero)
                return null;
            return t;
        }

        public static string? Find(Dictionary<string, string> map, string? ecode, DateTime? date, TimeSpan? time)
        {
            if (string.IsNullOrWhiteSpace(ecode) || date == null || time == null || time == TimeSpan.Zero)
                return null;
            return map.TryGetValue(Key(ecode, date.Value, time.Value), out var st) ? st : null;
        }

        // Unmapped device renamed with an ST Code suffix, e.g. 'HATHRAS(HU98)' -> HU98, accepted only
        // when that code is a real store. Devices were renamed this way from Sep-2026.
        private static string StCodeSql(string bm, string device, string saved) => $@"
               COALESCE({bm}.STCode COLLATE DATABASE_DEFAULT, {saved} COLLATE DATABASE_DEFAULT,
                   (SELECT TOP 1 l.STCode COLLATE DATABASE_DEFAULT FROM dbo.tblLocation l WITH (NOLOCK)
                    WHERE {device} LIKE '%(%)'
                      AND l.STCode COLLATE DATABASE_DEFAULT =
                          SUBSTRING({device}, LEN({device}) - CHARINDEX('(', REVERSE({device})) + 2,
                                    CHARINDEX('(', REVERSE({device})) - 2) COLLATE DATABASE_DEFAULT))";

        /// <param name="liveWholeRange">Read every day from ATTLOG (complete, but a remote scan);
        /// otherwise only days the daily job has not saved yet.</param>
        public static async Task<Dictionary<string, string>> LoadAsync(
            SqlConnection connection, IEnumerable<string?> ecodes, DateTime fromDate, DateTime toDate,
            CancellationToken cancellationToken = default, bool liveWholeRange = false)
        {
            var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var codes = ecodes.Where(c => !string.IsNullOrWhiteSpace(c)).Select(c => c!.Trim())
                              .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            if (codes.Count == 0) return map;

            // Last day the daily job has loaded; anything after it comes from ATTLOG directly.
            DateTime? lastLoaded;
            await using (var chk = new SqlCommand(
                "SELECT MAX(AttendanceDate) FROM dbo.tblAttendancePunchLocation WITH (NOLOCK) WHERE AttendanceDate >= @FromDate",
                connection) { CommandTimeout = 120 })
            {
                chk.Parameters.Add(new SqlParameter("@FromDate", SqlDbType.Date) { Value = fromDate.Date });
                var v = await chk.ExecuteScalarAsync(cancellationToken);
                lastLoaded = v == null || v == DBNull.Value ? null : Convert.ToDateTime(v);
            }
            var liveFrom = liveWholeRange || !lastLoaded.HasValue ? fromDate.Date : lastLoaded.Value.Date.AddDays(1);

            for (var offset = 0; offset < codes.Count; offset += ECodeChunkSize)
            {
                var chunk = codes.GetRange(offset, Math.Min(ECodeChunkSize, codes.Count - offset));
                var names = new List<string>(chunk.Count);
                var parameters = new List<SqlParameter>
                {
                    new SqlParameter("@FromDate", SqlDbType.Date) { Value = fromDate.Date },
                    new SqlParameter("@ToDate", SqlDbType.Date) { Value = toDate.Date },
                    new SqlParameter("@LiveFrom", SqlDbType.Date) { Value = liveFrom }
                };
                for (var i = 0; i < chunk.Count; i++)
                {
                    names.Add($"@pl{i}");
                    // NVarChar: tblAttendancePunchLocation.ECode is nvarchar, keeps IX_APL_ECode_Date seekable.
                    parameters.Add(new SqlParameter($"@pl{i}", SqlDbType.NVarChar, 100) { Value = chunk[i] });
                }
                var inList = string.Join(", ", names);

                // ATTLOG rows are copied to #att first (one remote scan), then mapped locally.
                var live = liveFrom <= toDate.Date;
                var preamble = live
                    ? $@"
        SELECT Employeecode, Logdatetime, Location INTO #att
        FROM [192.168.151.25].[SmartOfficedb].[dbo].ATTLOG
        WHERE Logdatetime >= @LiveFrom AND Logdatetime < DATEADD(DAY, 1, @ToDate)
          AND Employeecode IN ({inList});"
                    : "";
                var liveSelect = live
                    ? $@"
        UNION ALL
        SELECT a.Employeecode COLLATE DATABASE_DEFAULT, CAST(a.Logdatetime AS date),
               CONVERT(varchar(8), a.Logdatetime, 108),{StCodeSql("bm", "a.Location", "CAST(NULL AS nvarchar(100))")}
        FROM #att a
        LEFT JOIN dbo.tblBiomaxAttendanceLocationMap bm
            ON bm.DeviceLocation COLLATE DATABASE_DEFAULT = a.Location COLLATE DATABASE_DEFAULT AND bm.IsDeleted = 0
        WHERE a.Location IS NOT NULL"
                    : "";

                var sql = $@"
        SET NOCOUNT ON;{preamble}
        SELECT apl.ECode, apl.AttendanceDate, apl.PunchTime,{StCodeSql("bm", "apl.PunchLocation", "apl.PunchSTCode")} AS STCode
        FROM dbo.tblAttendancePunchLocation apl WITH (NOLOCK)
        LEFT JOIN dbo.tblBiomaxAttendanceLocationMap bm
            ON bm.DeviceLocation COLLATE DATABASE_DEFAULT = apl.PunchLocation COLLATE DATABASE_DEFAULT AND bm.IsDeleted = 0
        WHERE apl.ECode IN ({inList})
          AND apl.AttendanceDate BETWEEN @FromDate AND @ToDate
          AND apl.AttendanceDate < @LiveFrom
          AND apl.PunchLocation IS NOT NULL{liveSelect};";

                await using var cmd = new SqlCommand(sql, connection) { CommandTimeout = 600 };
                foreach (var p in parameters) cmd.Parameters.Add(p);

                await using var reader = await cmd.ExecuteReaderAsync(cancellationToken);
                while (await reader.ReadAsync(cancellationToken))
                {
                    if (reader.IsDBNull(0) || reader.IsDBNull(1) || reader.IsDBNull(3)) continue;
                    var st = reader.GetValue(3)?.ToString()?.Trim();
                    var time = ParseTime(reader.IsDBNull(2) ? null : reader.GetValue(2)?.ToString());
                    if (string.IsNullOrEmpty(st) || time == null) continue;
                    map[Key(reader.GetValue(0).ToString()!, Convert.ToDateTime(reader.GetValue(1)), time.Value)] = st;
                }
                await reader.CloseAsync();
            }
            return map;
        }
    }
}
