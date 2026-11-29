namespace Codegrove.Api;

/// <summary>
/// Settings for a hosted demo site (the "Demo" environment, see appsettings.Demo.json).
/// A demo site seeds the demo family, and since it sends no email it shows the parental-consent
/// link on screen the way Development does. Never turn this on for a site with real families.
/// </summary>
public sealed class DemoOptions
{
    /// <summary>Turns demo behavior on outside Development.</summary>
    public bool Enabled { get; set; }

    /// <summary>
    /// Password for the seeded demo accounts. Required when <see cref="Enabled"/> is set outside
    /// Development, so a public site never runs with the password that's printed in the README.
    /// </summary>
    public string? Password { get; set; }

    /// <summary>True when the confirm link may be echoed and demo accounts seeded.</summary>
    public bool Active(IHostEnvironment env) => env.IsDevelopment() || Enabled;

    /// <summary>The password to give demo accounts in this environment.</summary>
    public string AccountPassword(IHostEnvironment env)
    {
        if (!string.IsNullOrWhiteSpace(Password)) return Password;
        if (env.IsDevelopment()) return Data.Seeding.IdentitySeeder.DemoPassword;
        throw new InvalidOperationException(
            "Demo:Password must be set (8+ characters) when Demo:Enabled is true outside Development.");
    }
}
