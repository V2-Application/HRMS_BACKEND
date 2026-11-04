using HRMSAPI.DTO;
using HRMSAPI.Interfaces;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace HRMSAPI.Controllers
{
    /// <summary>
    /// Store-wise attendance feed consumed by the store team's own application.
    ///
    /// ONE endpoint: api/StoreAttendance/GetAttendance, callable as GET or POST.
    ///   mandatory : stCode(s), month, year
    ///   optional  : eCode(s), date(s) and the other filters, all multi-select
    ///
    /// DELIBERATELY UNAUTHENTICATED — requested so the calling application does not
    /// have to hold HRMS credentials. It is therefore READ-ONLY by construction:
    /// nothing here writes, and it serves only the already-materialised attendance
    /// table. It does return employee names, codes, punch times and store locations,
    /// so it should stay reachable from the internal network only.
    /// </summary>
    [ApiController]
    [Route("api/[controller]")]
    // 19-Oct-2026: was [AllowAnonymous] (store attendance + punches readable by anyone).
    // Now a login, or an outside system with  X-Api-Key: <IntegrationApiKey>.
    [AllowAnonymous]
    [HRMSAPI.Extension.RequireLoginOrApiKey]
    public class StoreAttendanceController : ControllerBase
    {
        private readonly IStoreAttendanceService _service;
        private readonly ILogger<StoreAttendanceController> _logger;

        public StoreAttendanceController(IStoreAttendanceService service, ILogger<StoreAttendanceController> logger)
        {
            _service = service;
            _logger = logger;
        }

        /// <summary>
        /// POST form — the full contract. Every optional filter is a JSON array.
        /// Returns all 42 attendance columns (Punch1..Punch12 included) plus the
        /// store's zone/region/cluster/state.
        /// </summary>
        [HttpPost("GetAttendance")]
        public async Task<IActionResult> GetAttendance([FromBody] StoreAttendanceRequestDto request,
            CancellationToken cancellationToken)
        {
            return await Run(request, cancellationToken);
        }

        /// <summary>
        /// GET form of the same endpoint, for callers that cannot easily POST a body.
        /// Multi-select fields are comma-separated, e.g.
        ///   ?stCode=ST001,ST002&amp;month=9&amp;year=2026&amp;eCode=V123,V456&amp;date=2026-09-01,2026-09-02
        /// </summary>
        [HttpGet("GetAttendance")]
        public async Task<IActionResult> GetAttendanceByQuery(
            [FromQuery(Name = "stCode")] string? stCode,
            [FromQuery] int? month,
            [FromQuery] int? year,
            [FromQuery(Name = "eCode")] string? eCode,
            [FromQuery(Name = "date")] string? date,
            [FromQuery(Name = "department")] string? department,
            [FromQuery(Name = "designation")] string? designation,
            [FromQuery(Name = "status")] string? status,
            [FromQuery(Name = "shiftName")] string? shiftName,
            [FromQuery] bool? isOnLeave,
            [FromQuery] bool? isRegularize,
            [FromQuery] bool? isHoliday,
            [FromQuery] bool activeEmployeesOnly = true,
            [FromQuery] int pageNumber = 1,
            [FromQuery] int pageSize = 500,
            [FromQuery] bool includeTotal = true,
            CancellationToken cancellationToken = default)
        {
            var dates = new List<DateTime>();
            foreach (var raw in SplitList(date))
            {
                if (!DateTime.TryParse(raw, out var parsed))
                    return BadRequest(new { Status = false, Message = $"'{raw}' is not a valid date. Use yyyy-MM-dd." });
                dates.Add(parsed.Date);
            }

            var request = new StoreAttendanceRequestDto
            {
                STCodes = SplitList(stCode),
                Month = month,
                Year = year,
                ECodes = SplitList(eCode),
                Dates = dates,
                Departments = SplitList(department),
                Designations = SplitList(designation),
                Statuses = SplitList(status),
                ShiftNames = SplitList(shiftName),
                IsOnLeave = isOnLeave,
                IsRegularize = isRegularize,
                IsHoliday = isHoliday,
                ActiveEmployeesOnly = activeEmployeesOnly,
                PageNumber = pageNumber,
                PageSize = pageSize,
                IncludeTotal = includeTotal
            };
            return await Run(request, cancellationToken);
        }

        private async Task<IActionResult> Run(StoreAttendanceRequestDto request, CancellationToken cancellationToken)
        {
            try
            {
                var (result, error) = await _service.GetStoreAttendanceAsync(request, cancellationToken);
                if (error != null)
                    return BadRequest(new { Status = false, Message = error });

                return Ok(new
                {
                    Status = true,
                    Message = "Attendance fetched successfully",
                    Data = result
                });
            }
            catch (OperationCanceledException)
            {
                // Client went away mid-query; not an error worth a 500.
                return StatusCode(499, new { Status = false, Message = "Request cancelled." });
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "StoreAttendance GetAttendance failed");
                return StatusCode(500, new { Status = false, Message = ex.Message });
            }
        }

        private static List<string> SplitList(string? value) =>
            string.IsNullOrWhiteSpace(value)
                ? new List<string>()
                : value.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).ToList();
    }
}
