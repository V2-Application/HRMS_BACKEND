using HRMSAPI.DTO;

namespace HRMSAPI.Interfaces
{
    public interface IStoreAttendanceService
    {
        /// <summary>
        /// Pan-India store-wise attendance, one page at a time.
        /// Returns (null, error) when the request fails validation.
        /// </summary>
        Task<(StoreAttendancePagedDto? Result, string? Error)> GetStoreAttendanceAsync(
            StoreAttendanceRequestDto request, CancellationToken cancellationToken = default);
    }
}
