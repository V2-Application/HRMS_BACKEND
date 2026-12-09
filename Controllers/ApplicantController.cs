//using ASN.EF_Models;
using Azure.Core;
using HRMSAPI.Data;
using HRMSAPI.Interfaces;
using HRMSAPI.Models.Candidate;
using Candidate = HRMSAPI.Models.Candidate.Candidate;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Data.SqlClient;
using Microsoft.EntityFrameworkCore;
using System.ComponentModel.DataAnnotations;
using System.Security.Claims;
using HRMSAPI.Extension;
using HRMSAPI.DTO;
using HRMSAPI.Controllers;
using System.Security.Principal;
using System.Text.Json;
using DocumentFormat.OpenXml.InkML;
using System.Net;

namespace HRMSAPI.Controllers
{
    [Route("api/[controller]")]
    [ApiController]
    [Microsoft.AspNetCore.Authorization.Authorize]
    // NOTE: controller-level RequirePageAccess removed — GetApplicantById and
    // applicantdetails/{id} are called from candidate workflows used by users
    // who may not have /applicant/list permission. Apply per-method gates to
    // admin-only actions when needed.
    public class ApplicantController : ControllerBase
    {
        public readonly ICandidateService _candidateService;
        private readonly IApplicantResumeService _resumeService;
        public ApplicantController(ICandidateService candidateService, IApplicantResumeService resumeService)
        {
            _candidateService = candidateService;
            _resumeService = resumeService;
        }

        // Resume bulk download is cut into parts of this size. Applicant resumes total
        // ~6.4 GB on prod, and a single download that big is one dropped connection away
        // from starting over; ~500 MB parts each retry on their own.
        private const long ResumePartSizeBytes = 500L * 1024 * 1024;

        /// <summary>
        /// GET api/Applicant/ResumeZipEstimate — what a resume download would contain.
        /// Database-only (no file is opened), so it is cheap enough to call on every
        /// filter change and lets the UI show the size before starting a big transfer.
        /// Dates are the APPLIED date and are inclusive of both days.
        /// </summary>
        [HttpGet("ResumeZipEstimate"), Authorize, RequirePageAccess("/applicant/list")]
        public async Task<IActionResult> ResumeZipEstimate(
            [FromQuery] DateTime? fromDate = null,
            [FromQuery] DateTime? toDate = null,
            [FromQuery] bool allDates = false,
            [FromQuery] int statusId = 0,
            [FromQuery] string searchTerm = "",
            CancellationToken cancellationToken = default)
        {
            var identity = HttpContext.User.Identity as ClaimsIdentity;
            var userClaims = AuthenticUserDetails.GetCurrentUserDetails(identity);
            if (userClaims == null || string.IsNullOrEmpty(userClaims.EmployeeId))
                return BadRequest(new { Status = false, Message = "Invalid user credentials." });

            if (!allDates && (fromDate == null || toDate == null))
                return BadRequest(new { Status = false, Message = "Provide both fromDate and toDate, or set allDates=true." });
            if (!allDates && fromDate > toDate)
                return BadRequest(new { Status = false, Message = "fromDate cannot be after toDate." });

            var plan = await _resumeService.BuildPlanAsync(userClaims, statusId, searchTerm,
                fromDate, toDate, allDates, ResumePartSizeBytes, cancellationToken);

            return Ok(new { Status = true, Data = plan });
        }

        /// <summary>
        /// GET api/Applicant/DownloadResumesZip — streams ONE part of the resume download.
        /// Call ResumeZipEstimate first to learn how many parts there are, then request
        /// part=1..N. Applicants whose file is missing on disk are skipped, not fatal, and
        /// every part carries a _manifest.csv explaining exactly what it holds.
        /// </summary>
        [HttpGet("DownloadResumesZip"), Authorize, RequirePageAccess("/applicant/list")]
        public async Task<IActionResult> DownloadResumesZip(
            [FromQuery] DateTime? fromDate = null,
            [FromQuery] DateTime? toDate = null,
            [FromQuery] bool allDates = false,
            [FromQuery] int statusId = 0,
            [FromQuery] string searchTerm = "",
            [FromQuery] int part = 1,
            CancellationToken cancellationToken = default)
        {
            var identity = HttpContext.User.Identity as ClaimsIdentity;
            var userClaims = AuthenticUserDetails.GetCurrentUserDetails(identity);
            if (userClaims == null || string.IsNullOrEmpty(userClaims.EmployeeId))
                return BadRequest(new { Status = false, Message = "Invalid user credentials." });

            if (!allDates && (fromDate == null || toDate == null))
                return BadRequest(new { Status = false, Message = "Provide both fromDate and toDate, or set allDates=true." });
            if (!allDates && fromDate > toDate)
                return BadRequest(new { Status = false, Message = "fromDate cannot be after toDate." });

            // Built on disk in the OS temp folder, then streamed with DeleteOnClose, so a
            // multi-hundred-MB ZIP never sits in memory. Same shape as the punches export.
            var tempPath = System.IO.Path.Combine(System.IO.Path.GetTempPath(), $"Resumes_{Guid.NewGuid():N}.zip");
            try
            {
                var result = await _resumeService.WritePartAsync(userClaims, statusId, searchTerm,
                    fromDate, toDate, allDates, ResumePartSizeBytes, part, tempPath, cancellationToken);

                // Audit trail: who took which CVs, when. Written here rather than in the
                // service because the IP and User-Agent only exist on HttpContext, and only
                // once the ZIP actually exists, so the log records what was really handed
                // over. LogDownloadAsync swallows its own failures -- a broken audit must
                // never cost the user a multi-GB download -- so no try/catch is needed here.
                await _resumeService.LogDownloadAsync(
                    userClaims, result, statusId, searchTerm, fromDate, toDate, allDates,
                    HttpContext.Connection.RemoteIpAddress?.ToString(),
                    Request.Headers.UserAgent.ToString(),
                    cancellationToken);

                // Counts travel in headers so the UI can report skips without opening the ZIP.
                // NOTE: HttpContext.Response, not ControllerBase.Response — the project has
                // its own `Response` DTO type which shadows the property in this namespace.
                HttpContext.Response.Headers["X-Resume-Part"] = $"{result.partNumber}/{result.partCount}";
                HttpContext.Response.Headers["X-Resume-Files-Written"] = result.filesWritten.ToString();
                HttpContext.Response.Headers["X-Resume-Files-Missing"] = result.filesMissingOnDisk.ToString();

                var stream = new System.IO.FileStream(tempPath, System.IO.FileMode.Open, System.IO.FileAccess.Read,
                    System.IO.FileShare.Read, 81920,
                    System.IO.FileOptions.DeleteOnClose | System.IO.FileOptions.Asynchronous);
                return File(stream, "application/zip", result.fileName);
            }
            catch (Exception ex) when (ex is InvalidOperationException or ArgumentOutOfRangeException)
            {
                if (System.IO.File.Exists(tempPath)) { try { System.IO.File.Delete(tempPath); } catch { } }
                return BadRequest(new { Status = false, Message = ex.Message });
            }
            catch
            {
                if (System.IO.File.Exists(tempPath)) { try { System.IO.File.Delete(tempPath); } catch { } }
                throw;
            }
        }

        [HttpPost]  
        public async Task<IActionResult> Insertnewcandidate([FromForm] CandidateUpdate details, [FromForm] CandidateDocs files)
        {
            try
            {
                if (details == null)
                    return BadRequest(new { Status = false, Message = "Candidate details are required" });

                // Handle lists
                details.familyMembersList = DeserializeList<CandidateUpdateFamilyMember>(details.FamilyMembersListJson);
                details.experienceList = DeserializeList<CandidateUpdateExperience>(details.ExperienceListJson);
                details.qualificationList = DeserializeList<CandidateUpdateQualification>(details.QualificationListJson);
                details.assignLocations = DeserializeList<AssignLocationHistoryrecord>(details.AssignLocationsListJson);

                var candidateDocs = new CandidateDocs
                {
                    PassportPhoto = files?.PassportPhoto,
                    Last3SalarySlip = files?.Last3SalarySlip ?? new List<IFormFile>(),
                    Last3BankStatement = files?.Last3BankStatement,
                    PrevOfferLetter = files?.PrevOfferLetter,
                    PanAttachment = files?.PanAttachment ?? new List<IFormFile>(),
                    AadharAttachment = files?.AadharAttachment ?? new List<IFormFile>(),
                    BankPassbookAttachment = files?.BankPassbookAttachment ?? new List<IFormFile>(),
                    EducationAttachment = files?.EducationAttachment ?? new List<IFormFile>(),
                    ResumeAttachment = files?.ResumeAttachment ?? new List<IFormFile>(),
                };
                var loginDetail = new JwtLoginDetailDto { EmployeeId = "1", role = "1" };
                string updatedBy = "1";
                var res = await _candidateService.UpdateData(details, candidateDocs, updatedBy, loginDetail);

                return StatusCode((int)res.StatusCode, new
                {
                    Status = res.Status,
                    Message = res.Message,
                    Data = res.Data
                });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { Status = false, Message = "An error occurred while processing your request" });
            }
        }



        [HttpGet("ExportToExcelApplicant")]
        public async Task<IActionResult> ExportToExcelApplicant([FromQuery] int StatusId = 0, [FromQuery] string searchTerm = "")
        {
            var identity = HttpContext.User.Identity as ClaimsIdentity;
            var userClaims = AuthenticUserDetails.GetCurrentUserDetails(identity);

            if (userClaims == null || string.IsNullOrEmpty(userClaims.EmployeeId))
            {
                return BadRequest(new
                {
                    Status = false,
                    Message = "Invalid user credentials."
                });
            }

            var fileBytes = await _candidateService.ExportApplicantListByStatusToExcelAsync(userClaims, StatusId, searchTerm);

            var fileName = $"ApplicantList_{DateTime.UtcNow:yyyyMMddHHmmss}.xlsx";
            return File(fileBytes, "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", fileName);
        }
        [HttpGet("GetApplicantById")]
        public async Task<IActionResult> GetApplicantById(int candidateId)
        {
            var candidate = await _candidateService.GetApplicantByIdAsync(candidateId);
            if (candidate == null)
            {
                return NotFound("Candidate not found");
            }

            return Ok(candidate);
        }

        [HttpPost("updateapplicantstatus")]

        public async Task<IActionResult> UpdateApplicantStatus([FromBody] UpdateStatusDto dto)
        {

            var result = await _candidateService.UpdateApplicantStatusAsync(dto);
            if (!result)
            {
                return NotFound("Candidate not found or update failed");
            }

            return Ok("Status updated successfully");
        }

        [HttpGet("applicantdetails/{candidateId}")]
        public async Task<IActionResult> GetApplicantDetails(int candidateId)
        {
            var candidate = await _candidateService.GetApplicantDetailsAsync(candidateId);
            if (candidate == null)
            {
                return NotFound("Candidate not found");
            }

            var result = new
            {
                key = candidate.id,
                firstName = candidate.firstName,
                email = candidate.emailAddress,
                dob = candidate.dob?.ToString("yyyy-MM-ddTHH:mm:ssZ"),
                designation = candidate.designation,
                phone = candidate.mobile,
                statusId = candidate.statusId,
                offer_letter = "https://morth.nic.in/sites/default/files/dd12-13_0.pdf",
                offer_letter_sent = 1,
                cv = "offerletter",
                type = "https://meet.google.com/abc-mnop-xyz",
                designationname = "Frontend Developer",
                interviewRounds = candidate.InterviewRounds?.Select(r => new
                {
                    round = r.RoundName,
                    interviewer = r.Interviewers?.Select(i => new { name = i.Name, feedback = i.Feedback }) ?? Enumerable.Empty<object>(),
                    level = r.Level,
                    status = r.Status,
                    remark = r.Remark
                }) ?? Enumerable.Empty<object>(),
                finalResult = candidate.InterviewRounds?.Any(r => r.Status == "Pending") == true ? "Pending" : "Completed"
            };

            return Ok(result);
        }
        [HttpGet("Applicantlist")]
        public async Task<IActionResult> GetApplicantlist(
     [FromQuery] int pageNumber = 1,
     [FromQuery] int pageSize = 10, [FromQuery] int StatusId = 0,
     [FromQuery] string searchTerm = "")
        {
            if (pageNumber < 1 || pageSize < 1)
            {
                return BadRequest(new Response
                {
                    Status = false,
                    Message = "Page number and page size must be greater than 0",
                    StatusCode = HttpStatusCode.BadRequest
                });
            }

            try
            {
                var response = await _candidateService.GetApplicantList(pageNumber, pageSize, StatusId, searchTerm);

                if (!response.Status)
                    return StatusCode((int)response.StatusCode, response);

                var candidates = (response.Data as dynamic)?.Candidates;

                if (candidates == null || !((IEnumerable<object>)candidates).Any())
                {
                    return NotFound(new Response
                    {
                        Status = false,
                        Message = "Candidates not found",
                        StatusCode = HttpStatusCode.NotFound
                    });
                }

                return Ok(response);
            }
            catch (Exception ex)
            {
                return StatusCode(StatusCodes.Status500InternalServerError, new Response
                {
                    Status = false,
                    Message = "An error occurred while processing the request",
                    StatusCode = HttpStatusCode.InternalServerError
                });
            }
        }


        [NonAction]
        private List<T> DeserializeList<T>(string json, JsonSerializerOptions options = null)
        {
            if (string.IsNullOrEmpty(json))
                return new List<T>(); // Return empty list if no data provided

            try
            {
                // Try deserializing as a list first
                var list = JsonSerializer.Deserialize<List<T>>(json, options);
                return list ?? new List<T>();
            }
            catch (JsonException)
            {
                try
                {
                    // If list fails, try deserializing as a single object
                    var singleItem = JsonSerializer.Deserialize<T>(json, options);
                    return singleItem != null ? new List<T> { singleItem } : new List<T>();
                }
                catch (JsonException)
                {
                    // If both fail, return an empty list instead of throwing an error
                    return new List<T>();
                }
            }
        }

        public class Response
        {
            public bool Status { get; set; }
            public string Message { get; set; }
            public System.Net.HttpStatusCode StatusCode { get; set; }
            public object Data { get; set; }
        }

        [HttpGet("GetApplicantListByStatus")]
        public async Task<IActionResult> GetApplicantListByStatus([FromQuery] int pageNumber = 1, [FromQuery] int pageSize = 10, [FromQuery] int StatusId = 0, [FromQuery] string searchTerm = "")
        {
            //try
            //{
            //    var response = await _candidateService.GetApplicantListByStatus(pageNumber, pageSize, StatusId, searchTerm);

            //    return Ok(new
            //    {
            //        Status = true,
            //        Message = "Data fetched successfully.",
            //        Candidates = response

            //    });
            //}
            //catch (Exception ex)
            //{

            //    return StatusCode(500, new
            //    {
            //        Status = false,
            //        Message = "An error occurred: " + ex.Message
            //    });
            //}

            if (pageNumber < 1 || pageSize < 1)
            {
                return BadRequest(new Response
                {
                    Status = false,
                    Message = "Page number and page size must be greater than 0",
                    StatusCode = HttpStatusCode.BadRequest
                });
            }

            var identity = HttpContext.User.Identity as ClaimsIdentity;
            var userClaims = AuthenticUserDetails.GetCurrentUserDetails(identity);

            if (userClaims == null || string.IsNullOrEmpty(userClaims.EmployeeId))
            {
                return BadRequest(new
                {
                    Status = false,
                    Message = "Invalid user credentials."
                });
            }

            try
            {
                var response = await _candidateService.GetApplicantListByStatus(userClaims, pageNumber, pageSize, StatusId, searchTerm);

                if (!response.Status)
                    return StatusCode((int)response.StatusCode, response);

                var candidates = (response.Data as dynamic)?.Candidates;

                if (candidates == null || !((IEnumerable<object>)candidates).Any())
                {
                    return NotFound(new Response
                    {
                        Status = false,
                        Message = "Candidates not found",
                        StatusCode = HttpStatusCode.NotFound
                    });
                }

                return Ok(response);
            }
            catch (Exception ex)
            {
                return StatusCode(StatusCodes.Status500InternalServerError, new Response
                {
                    Status = false,
                    Message = "An error occurred while processing the request",
                    StatusCode = HttpStatusCode.InternalServerError
                });
            }
        }

        [HttpPost("reopen")]
        public async Task<IActionResult> ReopenCandidate([FromBody] ReopenCandidateDto dto)
        {
            try
            {
                var identity = HttpContext.User.Identity as ClaimsIdentity;
                var userClaims = AuthenticUserDetails.GetCurrentUserDetails(identity);

                if (userClaims == null || string.IsNullOrEmpty(userClaims.EmployeeId))
                {
                    return BadRequest(new
                    {
                        Status = false,
                        Message = "Invalid user credentials."
                    });
                }

                var result = await _candidateService.ReopenCandidateAsync(dto, userClaims);

                if (!result)
                    return BadRequest("Candidate cannot be reopened");

                return Ok(new
                {
                    Status = true,
                    Message = "Candidate reopened successfully"
                });
            }
            // Validation failures ("Remarks are mandatory", "Only rejected candidates
            // can be reopened") are the user's to fix, so return 400 with the real
            // reason. The UI reads response.data.message and shows it.
            catch (InvalidOperationException ex)
            {
                return BadRequest(new
                {
                    Status = false,
                    Message = ex.Message
                });
            }
            catch (Exception ex)
            {
                return StatusCode(StatusCodes.Status500InternalServerError, new Response
                {
                    Status = false,
                    Message = "An error occurred while processing the request",
                    StatusCode = HttpStatusCode.InternalServerError
                });

            }
        }


        [HttpGet("by-interviewer/{interviewerId}")]
        public async Task<IActionResult> GetByInterviewer(long interviewerId)
        {
            try
            {
                var data = await _candidateService.GetInterviewsByInterviewerAsync(interviewerId);

                return Ok(new
                {
                    Status = true,
                    Message = "Interview schedules fetched successfully",
                    Data = data
                });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new
                {
                    Status = false,
                    Message = "An error occurred: " + ex.Message
                });
            }

        }
        [HttpGet("GetApplicantAssignDetails")]
        public async Task<IActionResult> GetApplicantAssignDetails()
        {
            try
            {
                var result = await _candidateService.GetApplicantAssignDetails();

                if (result == null || !result.Any())
                    return NotFound("No records found");

                return Ok(result);
            }
            catch (Exception ex)
            {
                return StatusCode(500, new
                {
                    message = "An error occurred while fetching applicant assign details",
                    error = ex.Message
                });
            }
        }
        [HttpGet("GetApplicantFeedBack")]
        public async Task<IActionResult> GetApplicantFeedBack()
        {
            try
            {
                var result = await _candidateService.GetApplicantFeedBack();

                if (result == null)
                    return NotFound("No records found");

                return Ok(result);
            }
            catch (Exception ex)
            {
                return StatusCode(500, new
                {
                    message = "An error occurred while fetching applicant feedback details",
                    error = ex.Message
                });
            }

        }
        [HttpPost("InterviewBackgroundProcess")]
        public async Task<IActionResult> Create([FromForm] InterviewBackgroundProcessDto dto, CancellationToken ct = default)
        {
            if (dto.CandidateId <= 0)
                return BadRequest("ApplicantId is required");

            var identity = HttpContext.User.Identity as ClaimsIdentity;
            var loginDetail = AuthenticUserDetails.GetCurrentUserDetails(identity);

            var result = await _candidateService.CreateBackgroundProcessAsync(dto, loginDetail, ct);

            if (!result.Status)
                return BadRequest(result);

            return Ok(result);
        }
        [HttpGet("GetInterviewBackgroundProcess")]
        public async Task<IActionResult> GetInterviewBackgroundProcess()
        {
            try
            {
                var result = await _candidateService.GetInterviewBackgroundProcess();

                if (result == null)
                    return NotFound("No records found");

                return Ok(result);
            }
            catch (Exception ex)
            {
                return StatusCode(500, new
                {
                    message = "An error occurred while fetching applicant feedback details",
                    error = ex.Message
                });
            }

        }
    }
}

