import { defineRailway, github, postgres, project, service, volume } from "railway/iac";

export default defineRailway((context) => {
  const database = postgres("Postgres");
  const uploads = volume("collavre-uploads");
  const web = service("Collavre", {
    source: github("sh1nj1/collavre", { branch: "main" }),
    preDeploy: "./bin/rails db:prepare db:seed",
    start: "bundle exec puma -C config/puma.rb",
    healthcheck: "/up",
    healthcheckTimeout: 120,
    env: {
      DATABASE_URL: database.env.DATABASE_URL,
      DEFAULT_URL_HOST: "${{RAILWAY_PUBLIC_DOMAIN}}",
      DEFAULT_USER_EMAIL: context.shared.DEFAULT_USER_EMAIL,
      DEFAULT_USER_PASSWORD: context.shared.DEFAULT_USER_PASSWORD,
      RAILWAY_RUN_UID: "0",
      SECRET_KEY_BASE: context.shared.SECRET_KEY_BASE,
      SOLID_QUEUE_IN_PUMA: "true",
    },
    volumeMounts: { "/rails/storage": uploads },
  });

  return project(context.projectName ?? "collavre", { resources: [database, web, uploads] });
});
