namespace HRMSAPI.DTO
{
    /// <summary>Raise request for the Employee Movement module. Only the "To" values the user
    /// changed need to be sent; anything left null keeps the employee's current value.</summary>
    public class EmployeeMovementCreateDto
    {
        public string Ecode { get; set; } = string.Empty;
        public int? ToLocationId { get; set; }
        /// <summary>For a location change: "PERMANENT" (default) or "TEMPORARY".</summary>
        public string? LocationTransferType { get; set; }
        /// <summary>Last day of a TEMPORARY location transfer.</summary>
        public DateTime? TempToDate { get; set; }
        public int? ToDepartmentId { get; set; }
        public int? ToSubDepartmentId1 { get; set; }
        public int? ToSubDepartmentId2 { get; set; }
        public int? ToSubDepartmentId3 { get; set; }
        public int? ToDesignationId { get; set; }
        public string? ToReportHeadEcode { get; set; }
        public DateTime EffectiveDate { get; set; }
        public string Reason { get; set; } = string.Empty;
        public decimal? ProposedCTC { get; set; }
        public string? Remarks { get; set; }
    }

    public class EmployeeMovementActionDto
    {
        /// <summary>"approve" or "reject".</summary>
        public string Action { get; set; } = string.Empty;
        public string? Remarks { get; set; }
        /// <summary>Handover checklist (release step), stored as-is.</summary>
        public string? ChecklistJson { get; set; }
    }

    public class EmployeeMovementSeatCheckDto
    {
        public int LocationId { get; set; }
        public int DepartmentId { get; set; }
        public int? SubDepartmentId1 { get; set; }
        public int? SubDepartmentId2 { get; set; }
        public int? SubDepartmentId3 { get; set; }
        public int DesignationId { get; set; }
    }

    public class EmployeeMovementCancelDto
    {
        public string? Remarks { get; set; }
    }

    public class EmployeeMovementDeptHodDto
    {
        public int DepartmentId { get; set; }
        /// <summary>HOD E-code; empty clears the department's HOD.</summary>
        public string? HodEcode { get; set; }
        /// <summary>1 (default) = HOD 1; 2 / 3 = additional HODs, allowed for the HR department only.</summary>
        public int? Slot { get; set; }
    }
}
