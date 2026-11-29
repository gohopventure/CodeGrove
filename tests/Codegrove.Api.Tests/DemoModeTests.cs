using System.Net;
using Codegrove.Api.Data.Seeding;
using Microsoft.AspNetCore.Hosting;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Hosting.Internal;

namespace Codegrove.Api.Tests;

/// <summary>A hosted demo site: the "Demo" environment from appsettings.Demo.json, on SQLite.</summary>
public sealed class DemoApiFactory : ApiFactory
{
    public const string Password = "demo-site-pass-7";

    protected override string EnvironmentName => "Demo";

    protected override void Configure(IWebHostBuilder builder)
    {
        builder.UseSetting("Seed:DemoAccounts", "true");
        builder.UseSetting("Demo:Password", Password);
    }
}

/// <summary>A real site: Production, with demo mode off (the default).</summary>
public sealed class ProductionApiFactory : ApiFactory
{
    protected override string EnvironmentName => "Production";
}

public class DemoModeTests(DemoApiFactory demo) : IClassFixture<DemoApiFactory>
{
    private static readonly int ThisYear = DateTime.UtcNow.Year;

    [Fact]
    public async Task Demo_site_seeds_the_demo_family_with_its_own_password()
    {
        var kid = demo.NewClient();
        var withReadmePassword = await kid.PostJson("/api/auth/login",
            new { login = "PixelFox42", password = IdentitySeeder.DemoPassword });
        Assert.NotEqual(HttpStatusCode.OK, withReadmePassword.StatusCode);

        foreach (var login in new[] { "PixelFox42", "ByteRunner", "parent@example.com" })
        {
            var ok = await demo.NewClient().PostJson("/api/auth/login", new { login, password = DemoApiFactory.Password });
            Assert.Equal(HttpStatusCode.OK, ok.StatusCode);
        }
    }

    [Fact]
    public async Task Demo_site_shows_the_consent_link_on_screen()
    {
        var parent = demo.NewClient();
        var reg = await parent.PostJson("/api/auth/register-parent",
            new { email = "demo-visitor@example.com", password = "parent-pass-1", confirmAdult = true });
        Assert.Equal(HttpStatusCode.OK, reg.StatusCode);

        var created = await parent.PostJson("/api/parent/children",
            new { userName = "DemoKid", password = "kid-password", birthYear = ThisYear - 10, birthMonth = 1 });
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        var url = (await created.Json()).GetProperty("devConfirmUrl").GetString();
        Assert.Contains("/consent/confirm?token=", url);
    }

    [Fact]
    public void Demo_mode_outside_Development_needs_a_password()
    {
        var env = new HostingEnvironment { EnvironmentName = "Demo" };
        var options = new DemoOptions { Enabled = true };
        Assert.Throws<InvalidOperationException>(() => options.AccountPassword(env));

        var dev = new HostingEnvironment { EnvironmentName = Environments.Development };
        Assert.Equal(IdentitySeeder.DemoPassword, new DemoOptions().AccountPassword(dev));
        Assert.False(new DemoOptions().Active(env));
    }
}

public class ProductionModeTests(ProductionApiFactory prod) : IClassFixture<ProductionApiFactory>
{
    [Fact]
    public async Task Production_never_shows_the_consent_link_or_seeds_demo_accounts()
    {
        var demoLogin = await prod.NewClient().PostJson("/api/auth/login",
            new { login = "PixelFox42", password = IdentitySeeder.DemoPassword });
        Assert.NotEqual(HttpStatusCode.OK, demoLogin.StatusCode);

        var parent = prod.NewClient();
        var reg = await parent.PostJson("/api/auth/register-parent",
            new { email = "real-parent@example.com", password = "parent-pass-1", confirmAdult = true });
        Assert.Equal(HttpStatusCode.OK, reg.StatusCode);

        var created = await parent.PostJson("/api/parent/children",
            new { userName = "RealKid", password = "kid-password", birthYear = DateTime.UtcNow.Year - 10, birthMonth = 1 });
        Assert.Equal(HttpStatusCode.Created, created.StatusCode);
        var body = await created.Json();
        Assert.Equal(System.Text.Json.JsonValueKind.Null, body.GetProperty("devConfirmUrl").ValueKind);
    }
}
