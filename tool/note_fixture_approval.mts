import { pathToFileURL } from 'node:url';
import { join } from 'node:path';
import type { FastifyInstance } from '../../GlobalSend/server/node_modules/fastify/fastify.js';

// Only installed on a fresh loopback fixture, never the application server.
export async function approveFixtureApplications(app: FastifyInstance, gsRoot: string, allowed: string[]) {
  const { accountFixture } = await import(pathToFileURL(join(gsRoot, 'server/test/sdk_account_fixture.ts')).href);
  const users = accountFixture(app, '/gs');
  app.addHook('onSend', async (request, reply, payload) => {
    if (request.url === '/gs/api/sdk/v1/authorization' && reply.statusCode === 200) {
      const { applicationId } = request.body as {applicationId:string};
      if (allowed.includes(applicationId)) {
        await users.approve('note-fixture', JSON.parse(String(payload)).id, applicationId);
      }
    }
    return payload;
  });
}
