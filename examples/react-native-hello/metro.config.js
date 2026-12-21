const { getDefaultConfig, mergeConfig } = require('@react-native/metro-config');

/**
 * Metro configuration
 * https://reactnative.dev/docs/metro
 *
 * @type {import('@react-native/metro-config').MetroConfig}
 */
const config = {
  // Under Nix, node_modules points into the store, which Metro only resolves
  // from inside its watch folders; chief-artificer's android backend lists
  // the app's dependency closure here. Unset (empty) everywhere else.
  watchFolders: (process.env.ARTIFICER_METRO_WATCH_FOLDERS ?? '')
    .split('\n')
    .filter(Boolean),
};

module.exports = mergeConfig(getDefaultConfig(__dirname), config);
