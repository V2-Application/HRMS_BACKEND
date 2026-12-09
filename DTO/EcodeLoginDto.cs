namespace HRMSAPI.DTO
{
    // Request body for api/Auth/EcodeLogin. Flag is optional:
    //   true or not sent -> login works as normal
    //   false            -> login is refused with "Contact to administrator"
    public class EcodeLoginDto : LoginDto
    {
        public bool? Flag { get; set; }
    }
}
