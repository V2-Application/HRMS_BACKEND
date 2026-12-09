using System.Data;
using HRMSAPI.Data;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;

namespace HRMSAPI.Controllers
{
    // 26-Oct-2026: active employees' E-code + contact number, for an outside app to sync daily.
    // Read-only. OPEN on request: no login, no API key. It returns every active employee's
    // mobile number, so every call is logged with the caller's IP. To lock it to the consuming
    // server without a code change, set appsettings  "ContactSyncAllowedIps": "10.0.0.5,10.0.0.6"
    // (empty / missing = open to all).
    //
    //   GET api/EmployeeContactSync                       -> full list of active employees
    //   GET api/EmployeeContactSync?since=2026-10-25      -> only what changed since then:
    //       added       = active employees created / joined / edited since 'since'
    //       inactivated = E-codes that left or were deactivated since 'since' (remove them)
    // Each response has syncedAt (server time); pass it as the next call's 'since'.
    [ApiController]
    [AllowAnonymous]
    [Route("api/[controller]")]
    public class EmployeeContactSyncController : ControllerBase
    {
        private readonly HRMSContext _db;
        private readonly IConfiguration _config;
        private readonly ILogger<EmployeeContactSyncController> _logger;

        public EmployeeContactSyncController(HRMSContext db, IConfiguration config, ILogger<EmployeeContactSyncController> logger)
        {
            _db = db;
            _config = config;
            _logger = logger;
        }

        private const string ActiveFilter =
            "e.IsActive = 1 AND ISNULL(e.IsDeleted, 0) = 0 AND e.DateOfLeft IS NULL";

        [HttpGet]
        public async Task<IActionResult> Get([FromQuery] DateTime? since, CancellationToken ct = default)
        {
            var ip = HttpContext.Connection.RemoteIpAddress;
            var ipText = ip == null ? "" : (ip.IsIPv4MappedToIPv6 ? ip.MapToIPv4() : ip).ToString();
            _logger.LogInformation("EmployeeContactSync called. IP: {Ip}, since: {Since}", ipText, since);

            var allowed = (_config["ContactSyncAllowedIps"] ?? "")
                .Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            if (allowed.Length > 0 && !allowed.Contains(ipText))
            {
                _logger.LogWarning("EmployeeContactSync blocked, IP {Ip} not in ContactSyncAllowedIps", ipText);
                return StatusCode(403, new { status = false, message = "This address is not allowed to call this API." });
            }

            if (since.HasValue && since.Value > DateTime.Now)
                return BadRequest(new { status = false, message = "'since' cannot be in the future." });

            var syncedAt = DateTime.Now;

            const string select = @"
SELECT
    e.Ecode                                                              AS ecode,
    LTRIM(RTRIM(CONCAT_WS(' ', e.FirstName, e.MiddleName, e.LastName)))  AS name,
    NULLIF(LTRIM(RTRIM(e.MOBILE)), '')                                   AS mobileNumber,
    NULLIF(LTRIM(RTRIM(e.MOBILE2)), '')                                  AS alternateMobileNumber,
    l.STCode                                                             AS storeCode,
    CONVERT(varchar(10), e.DOJ, 23)                                      AS doj{0}
FROM dbo.tblEmployee e
LEFT JOIN dbo.tblLocation l ON l.LocationId = e.LocationId
WHERE " + ActiveFilter + @"{1}
ORDER BY e.Ecode;";

            if (!since.HasValue)
            {
                var all = await QueryAsync(string.Format(select, "", ""), null, ct);
                return Ok(new { status = true, syncType = "full", syncedAt, count = all.Count, data = all });
            }

            var changeType = @",
    CASE WHEN e.CreatedOn >= @since OR e.DOJ >= CAST(@since AS date) THEN 'new' ELSE 'updated' END AS changeType";
            var deltaWhere = @"
  AND (e.CreatedOn >= @since OR e.DOJ >= CAST(@since AS date) OR e.UpdatedOn >= @since)";
            var added = await QueryAsync(string.Format(select, changeType, deltaWhere), since, ct);

            const string inactivatedSql = @"
SELECT e.Ecode AS ecode, CONVERT(varchar(10), e.DateOfLeft, 23) AS dateOfLeft
FROM dbo.tblEmployee e
WHERE NOT (" + ActiveFilter + @")
  AND (e.DateOfLeft >= CAST(@since AS date) OR e.UpdatedOn >= @since OR e.DeletedOn >= @since)
ORDER BY e.Ecode;";
            var inactivated = await QueryAsync(inactivatedSql, since, ct);

            return Ok(new
            {
                status = true,
                syncType = "delta",
                since = since.Value,
                syncedAt,
                addedCount = added.Count,
                inactivatedCount = inactivated.Count,
                added,
                inactivated
            });
        }

        private async Task<List<Dictionary<string, object?>>> QueryAsync(string sql, DateTime? since, CancellationToken ct)
        {
            var rows = new List<Dictionary<string, object?>>();
            var conn = _db.Database.GetDbConnection();
            if (conn.State != ConnectionState.Open) await conn.OpenAsync(ct);
            using var cmd = conn.CreateCommand();
            cmd.CommandText = sql;
            cmd.CommandType = CommandType.Text;
            cmd.CommandTimeout = 120;
            if (since.HasValue)
                cmd.Parameters.Add(new SqlParameter("@since", SqlDbType.DateTime) { Value = since.Value });
            using var rdr = await cmd.ExecuteReaderAsync(ct);
            while (await rdr.ReadAsync(ct))
            {
                var row = new Dictionary<string, object?>(rdr.FieldCount);
                for (int i = 0; i < rdr.FieldCount; i++)
                    row[rdr.GetName(i)] = rdr.IsDBNull(i) ? null : rdr.GetValue(i);
                rows.Add(row);
            }
            return rows;
        }
    }
}
