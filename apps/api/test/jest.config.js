/** @type {import('jest').Config} */
module.exports = {
  rootDir: '..',
  moduleFileExtensions: ['js', 'json', 'ts'],
  testRegex: '.*\\.spec\\.ts$',
  // isolatedModules: transpile each file on its own (fast); `npm run typecheck` type-checks src/ and test/.
  transform: {
    '^.+\\.ts$': ['ts-jest', { tsconfig: { isolatedModules: true } }],
    // `@fastify/middie` (pinned by `@nestjs/platform-fastify` >= 11.2.12) depends on
    // `path-to-regexp` 9, which ships ESM only; Jest's CommonJS runtime cannot
    // `require()` it. Compile that one package to CommonJS.
    '/node_modules/path-to-regexp/.+\\.js$': ['ts-jest', { tsconfig: { allowJs: true, isolatedModules: true } }],
  },
  transformIgnorePatterns: ['/node_modules/(?!(@fastify/middie/node_modules/)?path-to-regexp/)'],
  testEnvironment: 'node',
  roots: ['<rootDir>/src/', '<rootDir>/test/'],
  testTimeout: 30000,
};
