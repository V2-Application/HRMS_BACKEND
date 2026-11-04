namespace HRMSAPI.DTO
{
    /// <summary>
    /// Filter for the store-wise attendance API.
    ///
    /// MANDATORY: STCodes, Month, Year — the month is always the window, so the
    /// query is always bounded to one store set and one month.
    /// OPTIONAL: everything else. Every optional filter is a LIST (multi-select);
    /// omitting one, or sending an empty list, means "no restriction on that field".
    /// </summary>
    public class StoreAttendanceRequestDto
    {
        // ---- mandatory -------------------------------------------------------
        /// <summary>Store codes (tblLocation.STCode). At least one is required.</summary>
        public List<string>? STCodes { get; set; }
        /// <summary>Month 1-12.</summary>
        public int? Month { get; set; }
        /// <summary>Four-digit year.</summary>
        public int? Year { get; set; }

        // ---- optional, all multi-select --------------------------------------
        /// <summary>Specific employees. Empty = every employee at the selected stores.</summary>
        public List<string>? ECodes { get; set; }
        /// <summary>
        /// Specific days inside the selected month. Empty = the whole month.
        /// Every date supplied must fall within Month/Year.
        /// </summary>
        public List<DateTime>? Dates { get; set; }

        public List<string>? Departments { get; set; }
        public List<string>? Designations { get; set; }
        /// <summary>Status values as stored, e.g. Present / Absent / Half Day / Week Off.</summary>
        public List<string>? Statuses { get; set; }
        public List<string>? ShiftNames { get; set; }

        public List<int>? ZoneIds { get; set; }
        public List<int>? RegionIds { get; set; }
        public List<int>? ClusterIds { get; set; }
        public List<int>? StateIds { get; set; }

        public bool? IsOnLeave { get; set; }
        public bool? IsRegularize { get; set; }
        public bool? IsHoliday { get; set; }

        /// <summary>
        /// Only employees who are currently active (tblEmployee.IsActive = 1, not deleted).
        /// Defaults to TRUE — the store team wants its present staff, not past leavers.
        /// </summary>
        public bool ActiveEmployeesOnly { get; set; } = true;

        // ---- paging ----------------------------------------------------------
        public int PageNumber { get; set; } = 1;
        public int PageSize { get; set; } = 500;

        /// <summary>
        /// COUNT(*) costs about as much as the page itself. Callers that just walk pages
        /// until an empty one can set this false; TotalRows/TotalPages then come back null.
        /// </summary>
        public bool IncludeTotal { get; set; } = true;
    }

    /// <summary>
    /// One attendance row: every column of the materialised attendance table,
    /// plus the store hierarchy the row belongs to.
    /// </summary>
    public class StoreAttendanceRowDto
    {
        public int? EmpAttendanceId { get; set; }
        public long EmployeeId { get; set; }
        public string? EmployeeName { get; set; }
        public string? ECode { get; set; }
        public DateTime? AttendanceDate { get; set; }
        public string? MachineType { get; set; }
        public string? DesignationName { get; set; }
        public string? LocationName { get; set; }
        public string? STCode { get; set; }
        public string? DepartmentName { get; set; }

        public string? ShiftName { get; set; }
        public TimeSpan? ShiftStartTime { get; set; }
        public TimeSpan? ShiftEndTime { get; set; }
        public int? IsHoliday { get; set; }
        public string? HolidayName { get; set; }

        public TimeSpan? PunchIn { get; set; }
        public TimeSpan? PunchOut { get; set; }
        public string? Punch1 { get; set; }
        public string? Punch2 { get; set; }
        public string? Punch3 { get; set; }
        public string? Punch4 { get; set; }
        public string? Punch5 { get; set; }
        public string? Punch6 { get; set; }
        public string? Punch7 { get; set; }
        public string? Punch8 { get; set; }
        public string? Punch9 { get; set; }
        public string? Punch10 { get; set; }
        public string? Punch11 { get; set; }
        public string? Punch12 { get; set; }
        public int? ValidPunchCount { get; set; }

        public TimeSpan? RegularizePunchIn { get; set; }
        public TimeSpan? RegularizePunchOut { get; set; }
        public bool? IsRegularize { get; set; }
        public int? IsOnLeave { get; set; }

        public string? TotalWorkingMinutes { get; set; }
        public int? LateMinutes { get; set; }
        public int? EarlyMinutes { get; set; }
        public string? Status { get; set; }
        public decimal? TotalWorkingDays { get; set; }
        public string? TotalMonthlyWorkingHours { get; set; }

        /// <summary>
        /// ST Code of the store the punch-in was made at (the biometric device), falling back to
        /// the stored value — which is the employee's home store — when the device is unknown.
        /// </summary>
        public string? Location { get; set; }
        public string? PunchSource { get; set; }

        /// <summary>ST Code of the device the punch-in / punch-out was made at; null when unknown.</summary>
        public string? PunchInLocation { get; set; }
        public string? PunchOutLocation { get; set; }
        /// <summary>ST Code per punch ("Punch1" -> "U105"); only punches with a known device.</summary>
        public Dictionary<string, string>? PunchLocations { get; set; }

        // ---- store hierarchy, joined from tblLocation ------------------------
        public int? ZoneId { get; set; }
        public int? RegionId { get; set; }
        public int? ClusterId { get; set; }
        public int? StateId { get; set; }
    }

    public class StoreAttendancePagedDto
    {
        /// <summary>The window actually queried, echoed back so the caller can confirm it.</summary>
        public DateTime FromDate { get; set; }
        public DateTime ToDate { get; set; }

        public int PageNumber { get; set; }
        public int PageSize { get; set; }
        /// <summary>Null when the caller passed IncludeTotal = false.</summary>
        public long? TotalRows { get; set; }
        public int? TotalPages { get; set; }
        public int ReturnedRows { get; set; }
        public List<StoreAttendanceRowDto> Rows { get; set; } = new();
    }
}
