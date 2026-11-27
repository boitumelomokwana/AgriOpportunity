import type { ReactNode } from 'react';
import {
  ScrollView,
  StyleSheet,
  View,
  useWindowDimensions,
  type StyleProp,
  type ViewStyle,
} from 'react-native';
import { SafeAreaView } from 'react-native-safe-area-context';

import { colors, layout, spacing } from '@/constants/theme';

interface ScreenProps {
  children: ReactNode;
  scroll?: boolean;
  contentStyle?: StyleProp<ViewStyle>;
  style?: StyleProp<ViewStyle>;
  bottomInset?: boolean;
}

export function Screen({
  children,
  scroll = true,
  contentStyle,
  style,
  bottomInset = true,
}: ScreenProps) {
  const { width } = useWindowDimensions();
  // Keep long forms and lists readable on tablets and small browser windows
  // without changing the layout on phones.
  const constrained = width > layout.maxWidth;

  return (
    <SafeAreaView edges={['top', 'left', 'right']} style={[styles.safe, style]}>
      {scroll ? (
        <ScrollView
          contentContainerStyle={[
            styles.content,
            bottomInset && styles.bottomInset,
            constrained && styles.constrained,
            contentStyle,
          ]}
          keyboardShouldPersistTaps="handled"
          keyboardDismissMode="on-drag"
          automaticallyAdjustKeyboardInsets
          showsVerticalScrollIndicator={false}
        >
          {children}
        </ScrollView>
      ) : (
        <View style={styles.flex}>
          <View
            style={[
              styles.content,
              styles.flex,
              constrained && styles.constrained,
              contentStyle,
            ]}
          >
            {children}
          </View>
        </View>
      )}
    </SafeAreaView>
  );
}

const styles = StyleSheet.create({
  safe: {
    flex: 1,
    backgroundColor: colors.surfaceSoft,
  },
  flex: {
    flex: 1,
  },
  content: {
    paddingHorizontal: layout.screenPadding,
    paddingTop: spacing.sm,
  },
  constrained: {
    width: '100%',
    maxWidth: layout.maxWidth,
    alignSelf: 'center',
  },
  bottomInset: {
    paddingBottom: spacing.xxxl,
  },
});
