package checkregistry

import (
	"context"
	"errors"
	"testing"

	"github.com/grafana/grafana-app-sdk/logging"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	advisor "github.com/grafana/grafana/apps/advisor/pkg/apis/advisor/v0alpha1"
	"github.com/grafana/grafana/apps/advisor/pkg/app/checks/datasourcecheck"
	"github.com/grafana/grafana/apps/advisor/pkg/app/checks/plugincheck"
	"github.com/grafana/grafana/pkg/plugins"
	"github.com/grafana/grafana/pkg/plugins/repo"
	"github.com/grafana/grafana/pkg/services/datasources"
	"github.com/grafana/grafana/pkg/services/pluginsintegration/pluginchecker"
	"github.com/grafana/grafana/pkg/services/pluginsintegration/pluginstore"
	"github.com/grafana/grafana/pkg/services/pluginsintegration/provisionedplugins"
	"github.com/grafana/grafana/pkg/setting"
)

func TestService_Check(t *testing.T) {
	s := &Service{cfg: setting.NewCfg()}

	for _, id := range checkIDs {
		c, ok := s.Check(id)
		require.True(t, ok, id)
		assert.Equal(t, id, c.ID())
	}
	assert.Len(t, s.Checks(), len(checkIDs))

	_, ok := s.Check("unknown")
	assert.False(t, ok)
}

func TestService_UnreachablePluginCatalog(t *testing.T) {
	newService := func(checkForPluginUpdates bool) *Service {
		cfg := setting.NewCfg()
		cfg.CheckForPluginUpdates = checkForPluginUpdates
		store := pluginstore.NewFakePluginStore(pluginstore.Plugin{
			JSONData:  plugins.JSONData{ID: "unsigned-panel", Type: plugins.TypePanel, Name: "Unsigned panel"},
			Signature: plugins.SignatureStatusUnsigned,
		})
		updateChecker := pluginchecker.ProvideService(noProvisionedPlugins{}, noPinnedPlugins{})
		return ProvideService(nil, store, nil, nil, updateChecker, unreachableCatalog{}, nil, nil, nil, cfg, noPluginErrors{})
	}
	failures := func(t *testing.T, s *Service, checkID string, item any) []advisor.CheckReportFailure {
		t.Helper()
		c, ok := s.Check(checkID)
		require.True(t, ok)
		require.NoError(t, c.Init(t.Context()))
		items := []any{item}
		if item == nil {
			var err error
			items, err = c.Items(t.Context())
			require.NoError(t, err)
		}
		res := []advisor.CheckReportFailure{}
		for _, step := range c.Steps() {
			// The health check step calls the data source, which this test does not have.
			if step.ID() == datasourcecheck.HealthCheckStepID {
				continue
			}
			for _, it := range items {
				f, err := step.Run(t.Context(), logging.DefaultLogger, &advisor.CheckSpec{}, it)
				require.NoError(t, err)
				res = append(res, f...)
			}
		}
		return res
	}

	t.Run("plugin check still reports unsigned plugins when update checks are off", func(t *testing.T) {
		got := failures(t, newService(false), plugincheck.CheckID, nil)
		require.Len(t, got, 1)
		assert.Equal(t, plugincheck.UnsignedStepID, got[0].StepID)
		assert.Equal(t, "unsigned-panel", got[0].ItemID)
	})

	t.Run("data source check still reports missing plugins when update checks are off", func(t *testing.T) {
		ds := &datasources.DataSource{UID: "missing", Name: "Missing", Type: "not-installed"}
		got := failures(t, newService(false), datasourcecheck.CheckID, ds)
		require.Len(t, got, 1)
		assert.Equal(t, datasourcecheck.MissingPluginStepID, got[0].StepID)
		assert.Equal(t, "missing", got[0].ItemID)
	})

	t.Run("plugin check fails when update checks are on", func(t *testing.T) {
		c, ok := newService(true).Check(plugincheck.CheckID)
		require.True(t, ok)
		require.ErrorIs(t, c.Init(t.Context()), errUnreachable)
	})
}

var errUnreachable = errors.New("grafana.com is unreachable")

type unreachableCatalog struct{ repo.Service }

func (unreachableCatalog) GetPluginsInfo(context.Context, repo.GetPluginsInfoOptions, repo.CompatOpts) ([]repo.PluginInfo, error) {
	return nil, errUnreachable
}

type noPluginErrors struct{ plugins.ErrorResolver }

func (noPluginErrors) PluginErrors(context.Context) []*plugins.Error { return nil }

func (noPluginErrors) PluginError(context.Context, string) *plugins.Error { return nil }

type noPinnedPlugins struct{ pluginchecker.Preinstall }

func (noPinnedPlugins) IsPinned(string) bool { return false }

type noProvisionedPlugins struct{ provisionedplugins.Manager }

func (noProvisionedPlugins) ProvisionedPlugins(context.Context) ([]provisionedplugins.Plugin, error) {
	return nil, nil
}
