using System;

namespace NurseCall.Core
{
    /// <summary>
    /// What the login window says when signing in fails. Only a 401 means
    /// the email or password is wrong; telling a nurse that when the server
    /// is rate-limiting her, refusing the account, or simply down sends her
    /// off to reset a password that was right all along. The server's own
    /// wording is still never echoed for a 401 (it would leak whether the
    /// email exists).
    /// </summary>
    public static class LoginErrorText
    {
        public const string WrongCredentials = "Email yoki parol noto'g'ri";
        public const string TooManyAttempts = "Juda ko'p urinish bo'ldi — bir necha daqiqadan keyin qayta urinib ko'ring";
        public const string Forbidden = "Bu hisob bilan kirishga ruxsat yo'q — administratorga murojaat qiling";
        public const string InvalidInput = "Email manzili noto'g'ri kiritilgan";
        public const string ServerFault = "Serverda xatolik — parol bilan bog'liq emas. Birozdan keyin qayta urinib ko'ring";
        public const string Unreachable = "Serverga ulanib bo'lmadi — internetni tekshiring";

        public static string For(Exception error)
        {
            if (error is ApiException api)
            {
                if (api.IsUnauthorized) return WrongCredentials;
                if (api.Status == 429) return TooManyAttempts;
                if (api.Status == 403) return Forbidden;
                if (api.Status == 400 || api.Status == 422) return InvalidInput;
                return ServerFault;
            }
            return Unreachable;
        }
    }
}
