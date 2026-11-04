using HRMSAPI.DTO;
using Roomsy.DTOS.GenericsResponses;

namespace HRMSAPI.Interfaces
{
    public interface IRBACService
    {
        Task<ExecuteAndReponse> UpsertModules(List<ModuleDto> moduleDtos);
        Task<FetchAndResponse> GetRbacHierarchyAsync();
        // actor/ip/userAgent feed tblRBACChangeHistory; all optional so a caller
        // without an HTTP context still compiles (and is logged as "System").
        Task<ExecuteAndReponse> UpsertRbacNodes(List<RolePermissionPost> postrequest,
                                                long? actorEmployeeId = null,
                                                string? ipAddress = null,
                                                string? userAgent = null);
        Task<FetchAndResponse> GetModulesForUpsertAsync();
        Task<FetchAndResponse> GetRbacChangeHistoryAsync(int? roleId, DateTime? fromDate, DateTime? toDate,
                                                         string? changedBy, int top = 500);
        Task<ExecuteAndReponse> DeleteModuleAsync(int id);
        Task<ExecuteAndReponse> DeleteSubModuleAsync(int id);
        Task<ExecuteAndReponse> DeleteActionAsync(int id);
        Task<ExecuteAndReponse> DeleteFurtherPartAsync(int id);
        Task<ExecuteAndReponse> UpsertRoleAsync(RoleDto roleDto);
        Task<ExecuteAndReponse> DeleteRoleAsync(int id);
        Task<ExecuteAndReponse> UpsertEmployeeRoleAsync(EmployeeRoleDto employeeRoleDto);
        Task<FetchAndResponse> GetEmployeeRolesAsync(long employeeId);
        Task<ExecuteAndReponse> DeleteEmployeeRoleAsync(long employeeId, int roleId);
    }
}
