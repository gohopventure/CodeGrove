# Runtime image for the Codegrove API + SPA on Azure Container Apps.
# Built by deploy/deploy-demo-aca.sh with `az acr build` (in Azure, no Docker needed on your Mac),
# from deploy/out/api, which deploy/package.sh fills with the published API and wwwroot.
FROM mcr.microsoft.com/dotnet/aspnet:10.0
WORKDIR /app
COPY . .
# The aspnet image listens on 8080 and has a non-root "app" user.
USER $APP_UID
ENTRYPOINT ["dotnet", "Codegrove.Api.dll"]
