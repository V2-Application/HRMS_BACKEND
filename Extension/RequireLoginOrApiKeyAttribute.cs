using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;

namespace HRMSAPI.Extension
{
    /// <summary>
    /// For read endpoints that used to be fully anonymous and are not called by the HRMS website
    /// (an outside system may read them). Allows a logged-in user OR a caller sending the header
    ///   X-Api-Key: &lt;value of "IntegrationApiKey" in appsettings&gt;.
    /// When IntegrationApiKey is not configured, only logged-in users get through.
    /// Optionally also requires an RBAC page (SubModule name) for logged-in users.
    /// </summary>
    public class RequireLoginOrApiKeyAttribute : TypeFilterAttribute
    {
        public RequireLoginOrApiKeyAttribute(string requiredSubModule = "") : base(typeof(RequireLoginOrApiKeyFilter))
        {
            Arguments = new object[] { requiredSubModule };
        }
    }

    public class RequireLoginOrApiKeyFilter : IAsyncAuthorizationFilter
    {
        private readonly IConfiguration _config;
        private readonly string _subModule;

        public RequireLoginOrApiKeyFilter(IConfiguration config, string requiredSubModule)
        {
            _config = config;
            _subModule = requiredSubModule;
        }

        public async Task OnAuthorizationAsync(AuthorizationFilterContext context)
        {
            var http = context.HttpContext;

            var key = _config["IntegrationApiKey"];
            if (!string.IsNullOrWhiteSpace(key) && http.Request.Headers.TryGetValue("X-Api-Key", out var sent)
                && string.Equals(sent.ToString(), key, StringComparison.Ordinal))
                return; // trusted integration

            if (http.User?.Identity?.IsAuthenticated != true)
            {
                context.Result = new UnauthorizedObjectResult(new { status = false, message = "Login or a valid API key is required." });
                return;
            }

            if (!string.IsNullOrWhiteSpace(_subModule))
            {
                var (_, role) = EmployeeDataAccess.Caller(http.User);
                var cs = _config.GetConnectionString("DefaultConnection")!;
                if (!await EmployeeDataAccess.HasPageAsync(cs, role, _subModule))
                    context.Result = new ObjectResult(new { status = false, message = "You do not have access to this data." }) { StatusCode = 403 };
            }
        }
    }
}
